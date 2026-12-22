"""SQLite-backed conversation history with explicit memory and provider-state scoping."""

from contextlib import asynccontextmanager
import json
from pathlib import Path
from typing import Any
from uuid import uuid4

import aiosqlite


class MemoryStore:
    def __init__(self, database_path: str) -> None:
        self.database_path = database_path
        self._use_uri = database_path == ":memory:"
        self._connect_target = (
            f"file:alfred_brain_{uuid4().hex}?mode=memory&cache=shared"
            if self._use_uri
            else database_path
        )
        self._anchor_connection: aiosqlite.Connection | None = None

    @asynccontextmanager
    async def _connection(self):
        async with aiosqlite.connect(
            self._connect_target,
            uri=self._use_uri,
            timeout=30,
        ) as db:
            yield db

    async def initialize(self) -> None:
        if self._use_uri and self._anchor_connection is None:
            self._anchor_connection = await aiosqlite.connect(
                self._connect_target,
                uri=True,
                timeout=30,
            )
        elif not self._use_uri:
            Path(self.database_path).parent.mkdir(parents=True, exist_ok=True)

        async with self._connection() as db:
            # Serialize schema upgrades across workers to avoid concurrent ALTERs.
            await db.execute("BEGIN IMMEDIATE")
            await db.execute(
                """
                CREATE TABLE IF NOT EXISTS messages (
                    id INTEGER PRIMARY KEY AUTOINCREMENT,
                    client_app TEXT NOT NULL,
                    user_id TEXT NOT NULL,
                    conversation_id TEXT NOT NULL,
                    role TEXT NOT NULL CHECK (role IN ('user', 'assistant')),
                    content TEXT NOT NULL,
                    memory_scope TEXT NOT NULL DEFAULT 'app'
                        CHECK (memory_scope IN ('app', 'shared')),
                    provider_data TEXT,
                    created_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP
                )
                """
            )

            # Legacy turns default to app-private; never retroactively share history.
            cursor = await db.execute("PRAGMA table_info(messages)")
            columns = {row[1] for row in await cursor.fetchall()}
            await cursor.close()

            if "memory_scope" not in columns:
                await db.execute(
                    """
                    ALTER TABLE messages
                    ADD COLUMN memory_scope TEXT NOT NULL DEFAULT 'app'
                        CHECK (memory_scope IN ('app', 'shared'))
                    """
                )
            if "provider_data" not in columns:
                await db.execute("ALTER TABLE messages ADD COLUMN provider_data TEXT")

            await db.execute(
                """
                CREATE INDEX IF NOT EXISTS idx_messages_scope
                ON messages (user_id, client_app, conversation_id, id)
                """
            )
            await db.execute(
                """
                CREATE INDEX IF NOT EXISTS idx_messages_shared_scope
                ON messages (user_id, conversation_id, memory_scope, id)
                """
            )
            await db.commit()

        if not self._use_uri:
            # Conversation and model continuation data are private credentials-adjacent data.
            Path(self.database_path).chmod(0o600)

    async def close(self) -> None:
        """Close the anchor connection used to keep an in-memory database alive."""
        if self._anchor_connection is not None:
            await self._anchor_connection.close()
            self._anchor_connection = None

    async def get_context(
        self,
        *,
        client_app: str,
        user_id: str,
        conversation_id: str,
        memory_scope: str,
        limit: int,
    ) -> list[dict[str, Any]]:
        if limit < 0 or limit > 100:
            raise ValueError("Context limit must be between 0 and 100 messages.")
        if limit == 0:
            return []
        if memory_scope == "shared":
            query = """
                SELECT role, content, provider_data FROM messages
                WHERE user_id = ?
                  AND conversation_id = ?
                  AND (client_app = ? OR memory_scope = 'shared')
                ORDER BY id DESC LIMIT ?
            """
            params: tuple[object, ...] = (
                user_id,
                conversation_id,
                client_app,
                limit,
            )
        elif memory_scope == "app":
            query = """
                SELECT role, content, provider_data FROM messages
                WHERE user_id = ? AND client_app = ? AND conversation_id = ?
                ORDER BY id DESC LIMIT ?
            """
            params = (user_id, client_app, conversation_id, limit)
        else:
            raise ValueError("memory_scope must be 'app' or 'shared'.")

        async with self._connection() as db:
            cursor = await db.execute(query, params)
            rows = await cursor.fetchall()
            await cursor.close()

        context: list[dict[str, Any]] = []
        for role, content, provider_data_json in reversed(rows):
            item: dict[str, Any] = {"role": role, "content": content}
            if provider_data_json:
                item["provider_data"] = json.loads(provider_data_json)
            context.append(item)
        # A context window must begin with a user turn and contain complete turns.
        # Odd limits can otherwise leave a leading assistant message, which both
        # provider APIs reject or interpret inconsistently.
        while context and context[0]["role"] != "user":
            context.pop(0)
        while context and context[-1]["role"] != "assistant":
            context.pop()
        return context

    async def append_turn(
        self,
        *,
        client_app: str,
        user_id: str,
        conversation_id: str,
        user_message: str,
        assistant_message: str,
        memory_scope: str,
        provider_data: dict[str, Any] | None = None,
    ) -> None:
        if memory_scope not in {"app", "shared"}:
            raise ValueError("memory_scope must be 'app' or 'shared'.")

        provider_data_json = (
            json.dumps(provider_data, separators=(",", ":"), ensure_ascii=False)
            if provider_data is not None
            else None
        )
        async with self._connection() as db:
            await db.executemany(
                """
                INSERT INTO messages
                    (client_app, user_id, conversation_id, role, content,
                     memory_scope, provider_data)
                VALUES (?, ?, ?, ?, ?, ?, ?)
                """,
                [
                    (
                        client_app,
                        user_id,
                        conversation_id,
                        "user",
                        user_message,
                        memory_scope,
                        None,
                    ),
                    (
                        client_app,
                        user_id,
                        conversation_id,
                        "assistant",
                        assistant_message,
                        memory_scope,
                        provider_data_json,
                    ),
                ],
            )
            await db.commit()
