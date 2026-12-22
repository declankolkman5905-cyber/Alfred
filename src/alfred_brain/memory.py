"""SQLite-backed conversation history with explicit memory scoping."""

from pathlib import Path

import aiosqlite


class MemoryStore:
    def __init__(self, database_path: str) -> None:
        self.database_path = database_path

    async def initialize(self) -> None:
        path = Path(self.database_path)
        if self.database_path != ":memory:":
            path.parent.mkdir(parents=True, exist_ok=True)

        async with aiosqlite.connect(self.database_path) as db:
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
                    created_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP
                )
                """
            )

            # Upgrade databases created before per-message memory consent existed.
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

    async def get_context(
        self,
        *,
        client_app: str,
        user_id: str,
        conversation_id: str,
        memory_scope: str,
        limit: int,
    ) -> list[dict[str, str]]:
        if memory_scope == "shared":
            # A shared read sees this client's own history plus only turns whose
            # writer explicitly opted into sharing. Other clients' app-private
            # turns remain invisible even when IDs happen to match.
            query = """
                SELECT role, content FROM messages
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
                SELECT role, content FROM messages
                WHERE user_id = ? AND client_app = ? AND conversation_id = ?
                ORDER BY id DESC LIMIT ?
            """
            params = (user_id, client_app, conversation_id, limit)
        else:
            raise ValueError("memory_scope must be 'app' or 'shared'.")

        async with aiosqlite.connect(self.database_path) as db:
            cursor = await db.execute(query, params)
            rows = await cursor.fetchall()
            await cursor.close()

        return [{"role": row[0], "content": row[1]} for row in reversed(rows)]

    async def append_turn(
        self,
        *,
        client_app: str,
        user_id: str,
        conversation_id: str,
        user_message: str,
        assistant_message: str,
        memory_scope: str,
    ) -> None:
        if memory_scope not in {"app", "shared"}:
            raise ValueError("memory_scope must be 'app' or 'shared'.")

        async with aiosqlite.connect(self.database_path) as db:
            await db.executemany(
                """
                INSERT INTO messages
                    (client_app, user_id, conversation_id, role, content, memory_scope)
                VALUES (?, ?, ?, ?, ?, ?)
                """,
                [
                    (
                        client_app,
                        user_id,
                        conversation_id,
                        "user",
                        user_message,
                        memory_scope,
                    ),
                    (
                        client_app,
                        user_id,
                        conversation_id,
                        "assistant",
                        assistant_message,
                        memory_scope,
                    ),
                ],
            )
            await db.commit()
