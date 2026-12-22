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
                    created_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP
                )
                """
            )
            await db.execute(
                """
                CREATE INDEX IF NOT EXISTS idx_messages_scope
                ON messages (user_id, client_app, conversation_id, id)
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
            query = """
                SELECT role, content FROM messages
                WHERE user_id = ? AND conversation_id = ?
                ORDER BY id DESC LIMIT ?
            """
            params: tuple[object, ...] = (user_id, conversation_id, limit)
        else:
            query = """
                SELECT role, content FROM messages
                WHERE user_id = ? AND client_app = ? AND conversation_id = ?
                ORDER BY id DESC LIMIT ?
            """
            params = (user_id, client_app, conversation_id, limit)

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
    ) -> None:
        async with aiosqlite.connect(self.database_path) as db:
            await db.executemany(
                """
                INSERT INTO messages
                    (client_app, user_id, conversation_id, role, content)
                VALUES (?, ?, ?, ?, ?)
                """,
                [
                    (client_app, user_id, conversation_id, "user", user_message),
                    (client_app, user_id, conversation_id, "assistant", assistant_message),
                ],
            )
            await db.commit()
