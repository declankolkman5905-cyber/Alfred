"""SQLite-backed conversation history and explicitly saved user memories."""

from contextlib import asynccontextmanager
from datetime import datetime, timezone
import json
import math
from pathlib import Path
import re
from typing import Any
from uuid import uuid4

import aiosqlite


MAX_MEMORY_ITEMS_PER_CLIENT_USER = 100
MAX_MEMORY_CONTENT_CHARS = 2_000
MAX_WORKING_SUMMARY_CHARS = 2_400
MAX_WORKING_SUMMARY_ENTRIES = 12

_MEMORY_TOKEN_PATTERN = re.compile(r"[^\W_]+", re.UNICODE)
_MEMORY_STOP_WORDS = frozenset(
    {
        "a", "an", "and", "are", "as", "at", "be", "but", "by", "for",
        "from", "how", "i", "in", "is", "it", "me", "my", "of", "on",
        "or", "our", "the", "their", "this", "to", "us", "was", "we",
        "what", "when", "where", "which", "who", "why", "with", "you",
        "your",
    }
)


_MEMORY_SUFFIXES = (
    "izations",
    "ization",
    "ations",
    "ation",
    "ments",
    "ment",
    "ings",
    "ing",
    "ies",
    "ied",
    "ers",
    "er",
    "ize",
    "ise",
    "ed",
    "es",
    "s",
)


def _memory_stem(token: str) -> str:
    """Strip a few common English suffixes so inflected words still match."""
    for _ in range(2):
        for suffix in _MEMORY_SUFFIXES:
            if token.endswith(suffix) and len(token) - len(suffix) >= 4:
                token = token[: -len(suffix)]
                break
        else:
            break
    return token


def _memory_tokens(value: str) -> list[str]:
    """Normalize text for lightweight, offline lexical memory retrieval."""
    tokens: list[str] = []
    for raw_token in _MEMORY_TOKEN_PATTERN.findall(value.casefold()):
        if len(raw_token) > 1 and raw_token not in _MEMORY_STOP_WORDS:
            tokens.append(_memory_stem(raw_token))
    return tokens


_SUMMARY_SPLIT_PATTERN = re.compile(r"(?<=[.!?])\s+|\n+")
_SUMMARY_SECRET_PATTERN = re.compile(
    r"(?i)(?:api[_ -]?key|access[_ -]?token|password|passphrase|client[_ -]?secret|"
    r"authorization|bearer|private key)\s*[:=]\s*\S+"
)
_SUMMARY_CREDENTIAL_PATTERN = re.compile(
    r"\b(?:sk-[A-Za-z0-9_-]{12,}|AIza[0-9A-Za-z_-]{20,})\b"
)
_SUMMARY_SIGNAL_WORDS = frozenset(
    {
        "always", "avoid", "budget", "chose", "decision", "decided", "deadline",
        "goal", "important", "must", "need", "never", "next", "prefer",
        "preference", "project", "requirement", "should", "want",
    }
)


def _summary_entries(text: str, speaker: str) -> list[str]:
    """Split one turn into short, attributed, secret-filtered summary candidates."""
    entries: list[str] = []
    for piece in _SUMMARY_SPLIT_PATTERN.split(text.strip()):
        sentence = re.sub(r"\s+", " ", piece).strip()
        if not sentence:
            continue
        if _SUMMARY_SECRET_PATTERN.search(sentence) or _SUMMARY_CREDENTIAL_PATTERN.search(sentence):
            continue
        if len(sentence) > 360:
            sentence = sentence[:357].rsplit(" ", 1)[0].rstrip(" ,;:") + "..."
        entries.append(f"{speaker}: {sentence}")
    return entries


def compact_working_summary(
    existing_summary: str,
    user_message: str,
    assistant_message: str,
) -> str:
    """Create a bounded extractive recap with no model call or external dependency."""
    candidates = list(existing_summary.splitlines())
    candidates.extend(_summary_entries(user_message, "User"))
    candidates.extend(_summary_entries(assistant_message, "ALFRED"))

    unique: list[str] = []
    seen: set[str] = set()
    for entry in candidates:
        normalized = entry.casefold().strip()
        if normalized and normalized not in seen:
            seen.add(normalized)
            unique.append(entry)

    def importance(entry: str, index: int) -> tuple[float, int]:
        role, _, sentence = entry.partition(": ")
        words = set(_memory_tokens(sentence))
        signal_count = len(words & _SUMMARY_SIGNAL_WORDS)
        role_weight = 1.5 if role == "User" else 1.0
        detail_weight = min(len(words), 20) / 20
        recency_weight = index / max(1, len(unique))
        return (
            role_weight + 1.5 * min(signal_count, 2) + detail_weight + recency_weight,
            index,
        )

    ranked = sorted(
        enumerate(unique),
        key=lambda item: importance(item[1], item[0]),
        reverse=True,
    )
    selected: list[tuple[int, str]] = []
    used_chars = 0
    for index, entry in ranked:
        added_chars = len(entry) + (1 if selected else 0)
        if len(selected) >= MAX_WORKING_SUMMARY_ENTRIES:
            continue
        if used_chars + added_chars > MAX_WORKING_SUMMARY_CHARS:
            continue
        selected.append((index, entry))
        used_chars += added_chars

    selected.sort(key=lambda item: item[0])
    return "\n".join(entry for _, entry in selected)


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
            await db.execute(
                """
                CREATE TABLE IF NOT EXISTS provider_usage (
                    provider TEXT NOT NULL CHECK (provider IN ('gemini', 'anthropic', 'openai')),
                    month_utc TEXT NOT NULL,
                    request_count INTEGER NOT NULL DEFAULT 0 CHECK (request_count >= 0),
                    PRIMARY KEY (provider, month_utc)
                )
                """
            )

            # Older databases restricted provider names to Gemini and Anthropic only.
            # Rebuild the small usage ledger so ChatGPT (OpenAI) reservations can be stored.
            cursor = await db.execute(
                "SELECT sql FROM sqlite_master WHERE type = 'table' AND name = 'provider_usage'"
            )
            usage_schema = await cursor.fetchone()
            await cursor.close()
            usage_table_sql = usage_schema[0] if usage_schema and usage_schema[0] else ""
            if "'openai'" not in usage_table_sql:
                await db.execute("DROP TABLE IF EXISTS provider_usage_legacy")
                await db.execute("ALTER TABLE provider_usage RENAME TO provider_usage_legacy")
                await db.execute(
                    """
                    CREATE TABLE provider_usage (
                        provider TEXT NOT NULL
                            CHECK (provider IN ('gemini', 'anthropic', 'openai')),
                        month_utc TEXT NOT NULL,
                        request_count INTEGER NOT NULL DEFAULT 0 CHECK (request_count >= 0),
                        PRIMARY KEY (provider, month_utc)
                    )
                    """
                )
                await db.execute(
                    """
                    INSERT INTO provider_usage (provider, month_utc, request_count)
                    SELECT provider, month_utc, request_count FROM provider_usage_legacy
                    """
                )
                await db.execute("DROP TABLE provider_usage_legacy")
            await db.execute(
                """
                CREATE TABLE IF NOT EXISTS memories (
                    id TEXT PRIMARY KEY,
                    client_app TEXT NOT NULL,
                    user_id TEXT NOT NULL,
                    content TEXT NOT NULL CHECK (length(content) BETWEEN 1 AND 2000),
                    memory_scope TEXT NOT NULL DEFAULT 'app'
                        CHECK (memory_scope IN ('app', 'shared')),
                    created_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP
                )
                """
            )

            await db.execute(
                """
                CREATE TABLE IF NOT EXISTS working_summaries (
                    client_app TEXT NOT NULL,
                    user_id TEXT NOT NULL,
                    conversation_id TEXT NOT NULL,
                    memory_scope TEXT NOT NULL CHECK (memory_scope IN ('app', 'shared')),
                    content TEXT NOT NULL
                        CHECK (length(content) BETWEEN 1 AND 2400),
                    updated_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP,
                    PRIMARY KEY (client_app, user_id, conversation_id, memory_scope)
                )
                """
            )
            await db.execute(
                """
                CREATE INDEX IF NOT EXISTS idx_memories_owner
                ON memories (user_id, client_app, created_at DESC)
                """
            )
            await db.execute(
                """
                CREATE INDEX IF NOT EXISTS idx_memories_shared
                ON memories (user_id, memory_scope, created_at DESC)
                """
            )
            await db.commit()

        if not self._use_uri:
            # Conversation and saved memory data are private user information.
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


    async def reserve_provider_call(self, *, provider: str, monthly_limit: int) -> bool:
        """Atomically reserve one cloud request inside the current UTC-month limit.

        Failed provider calls still count because a timeout does not prove the upstream
        service did not process or bill the request.
        """
        if provider not in {"gemini", "anthropic", "openai"}:
            raise ValueError("Usage can only be reserved for gemini, anthropic, or openai.")
        if monthly_limit < 0:
            raise ValueError("Monthly request limit cannot be negative.")

        month_utc = datetime.now(timezone.utc).strftime("%Y-%m")
        async with self._connection() as db:
            await db.execute("BEGIN IMMEDIATE")
            cursor = await db.execute(
                """
                SELECT request_count FROM provider_usage
                WHERE provider = ? AND month_utc = ?
                """,
                (provider, month_utc),
            )
            row = await cursor.fetchone()
            await cursor.close()
            current_count = row[0] if row is not None else 0
            if current_count >= monthly_limit:
                await db.rollback()
                return False

            await db.execute(
                """
                INSERT INTO provider_usage (provider, month_utc, request_count)
                VALUES (?, ?, 1)
                ON CONFLICT(provider, month_utc)
                DO UPDATE SET request_count = request_count + 1
                """,
                (provider, month_utc),
            )
            await db.commit()
        return True

    async def get_provider_usage(self) -> dict[str, int]:
        """Return this month's request counts without exposing provider credentials."""
        month_utc = datetime.now(timezone.utc).strftime("%Y-%m")
        async with self._connection() as db:
            cursor = await db.execute(
                """
                SELECT provider, request_count FROM provider_usage
                WHERE month_utc = ?
                """,
                (month_utc,),
            )
            rows = await cursor.fetchall()
            await cursor.close()
        return {"gemini": 0, "anthropic": 0, "openai": 0, **dict(rows)}

    async def add_memory(
        self,
        *,
        client_app: str,
        user_id: str,
        content: str,
        memory_scope: str,
    ) -> dict[str, str]:
        """Save one explicitly supplied memory under the authenticated app identity."""
        normalized = content.strip()
        if not normalized or len(normalized) > MAX_MEMORY_CONTENT_CHARS:
            raise ValueError("Memory content must contain between 1 and 2000 characters.")
        if memory_scope not in {"app", "shared"}:
            raise ValueError("memory_scope must be 'app' or 'shared'.")

        memory_id = uuid4().hex
        async with self._connection() as db:
            await db.execute("BEGIN IMMEDIATE")
            cursor = await db.execute(
                """
                SELECT COUNT(*) FROM memories
                WHERE client_app = ? AND user_id = ?
                """,
                (client_app, user_id),
            )
            row = await cursor.fetchone()
            await cursor.close()
            if row is None or row[0] >= MAX_MEMORY_ITEMS_PER_CLIENT_USER:
                await db.rollback()
                raise ValueError("The saved-memory limit for this app and user has been reached.")

            await db.execute(
                """
                INSERT INTO memories (id, client_app, user_id, content, memory_scope)
                VALUES (?, ?, ?, ?, ?)
                """,
                (memory_id, client_app, user_id, normalized, memory_scope),
            )
            cursor = await db.execute(
                """
                SELECT id, content, memory_scope, created_at
                FROM memories WHERE id = ?
                """,
                (memory_id,),
            )
            saved = await cursor.fetchone()
            await cursor.close()
            await db.commit()

        if saved is None:
            raise RuntimeError("Saved memory could not be read after insertion.")
        return {
            "id": saved[0],
            "content": saved[1],
            "memory_scope": saved[2],
            "created_at": saved[3],
        }

    async def get_memories(
        self,
        *,
        client_app: str,
        user_id: str,
        memory_scope: str,
        limit: int = 20,
    ) -> list[dict[str, str]]:
        """Return app-owned memories, plus other apps' shared memories when opted in."""
        if limit < 0 or limit > 100:
            raise ValueError("Memory limit must be between 0 and 100.")
        if memory_scope not in {"app", "shared"}:
            raise ValueError("memory_scope must be 'app' or 'shared'.")
        if limit == 0:
            return []

        if memory_scope == "shared":
            query = """
                SELECT id, content, memory_scope, created_at FROM memories
                WHERE user_id = ?
                  AND (client_app = ? OR memory_scope = 'shared')
                ORDER BY created_at DESC, id DESC LIMIT ?
            """
            params: tuple[object, ...] = (user_id, client_app, limit)
        else:
            query = """
                SELECT id, content, memory_scope, created_at FROM memories
                WHERE user_id = ? AND client_app = ?
                ORDER BY created_at DESC, id DESC LIMIT ?
            """
            params = (user_id, client_app, limit)

        async with self._connection() as db:
            cursor = await db.execute(query, params)
            rows = await cursor.fetchall()
            await cursor.close()
        return [
            {
                "id": row[0],
                "content": row[1],
                "memory_scope": row[2],
                "created_at": row[3],
            }
            for row in rows
        ]

    async def get_working_summary(
        self,
        *,
        client_app: str,
        user_id: str,
        conversation_id: str,
        memory_scope: str,
    ) -> str:
        """Read a compact recap isolated to one app, user, conversation, and scope."""
        if memory_scope not in {"app", "shared"}:
            raise ValueError("memory_scope must be 'app' or 'shared'.")
        async with self._connection() as db:
            cursor = await db.execute(
                """
                SELECT content FROM working_summaries
                WHERE client_app = ? AND user_id = ? AND conversation_id = ?
                  AND memory_scope = ?
                """,
                (client_app, user_id, conversation_id, memory_scope),
            )
            row = await cursor.fetchone()
            await cursor.close()
        return row[0] if row is not None else ""

    async def update_working_summary(
        self,
        *,
        client_app: str,
        user_id: str,
        conversation_id: str,
        memory_scope: str,
        user_message: str,
        assistant_message: str,
    ) -> str:
        """Atomically extend this conversation's bounded local working summary."""
        if memory_scope not in {"app", "shared"}:
            raise ValueError("memory_scope must be 'app' or 'shared'.")
        async with self._connection() as db:
            await db.execute("BEGIN IMMEDIATE")
            cursor = await db.execute(
                """
                SELECT content FROM working_summaries
                WHERE client_app = ? AND user_id = ? AND conversation_id = ?
                  AND memory_scope = ?
                """,
                (client_app, user_id, conversation_id, memory_scope),
            )
            row = await cursor.fetchone()
            await cursor.close()
            summary = compact_working_summary(
                row[0] if row is not None else "",
                user_message,
                assistant_message,
            )
            if not summary:
                await db.rollback()
                return ""
            await db.execute(
                """
                INSERT INTO working_summaries
                    (client_app, user_id, conversation_id, memory_scope, content)
                VALUES (?, ?, ?, ?, ?)
                ON CONFLICT(client_app, user_id, conversation_id, memory_scope)
                DO UPDATE SET content = excluded.content,
                              updated_at = CURRENT_TIMESTAMP
                """,
                (client_app, user_id, conversation_id, memory_scope, summary),
            )
            await db.commit()
        return summary

    async def retrieve_memories(
        self,
        *,
        client_app: str,
        user_id: str,
        memory_scope: str,
        query: str,
        limit: int = 12,
    ) -> list[dict[str, str]]:
        """Return the most request-relevant memories without crossing ownership scopes.

        This is a small BM25-style lexical ranker over at most 100 authorized records,
        with light suffix normalization so words like "summarize" match "summaries".
        It is deterministic, offline, and intentionally does not pretend to be semantic
        embedding search. Empty or stop-word-only queries retain recency ordering.
        """
        if limit < 0 or limit > 100:
            raise ValueError("Memory limit must be between 0 and 100.")
        if memory_scope not in {"app", "shared"}:
            raise ValueError("memory_scope must be 'app' or 'shared'.")
        if limit == 0:
            return []

        candidates = await self.get_memories(
            client_app=client_app,
            user_id=user_id,
            memory_scope=memory_scope,
            limit=MAX_MEMORY_ITEMS_PER_CLIENT_USER,
        )
        if not candidates:
            return []

        query_terms = _memory_tokens(query)
        if not query_terms:
            return candidates[:limit]

        query_phrase = " ".join(query_terms)
        document_terms = [_memory_tokens(item["content"]) for item in candidates]
        document_counts: list[dict[str, int]] = []
        for terms in document_terms:
            counts: dict[str, int] = {}
            for term in terms:
                counts[term] = counts.get(term, 0) + 1
            document_counts.append(counts)

        unique_query_terms = sorted(set(query_terms))
        document_frequency = {
            term: sum(1 for counts in document_counts if term in counts)
            for term in unique_query_terms
        }
        document_count = len(candidates)
        average_length = max(
            1.0,
            sum(len(terms) for terms in document_terms) / document_count,
        )

        ranked: list[tuple[float, int, dict[str, str]]] = []
        for index, (item, terms, counts) in enumerate(
            zip(candidates, document_terms, document_counts, strict=True)
        ):
            document_length = len(terms)
            score = 0.0
            matched_terms = 0
            for term in unique_query_terms:
                frequency = counts.get(term, 0)
                if frequency == 0:
                    continue
                matched_terms += 1
                frequency_in_docs = document_frequency[term]
                inverse_document_frequency = math.log(
                    1.0
                    + (document_count - frequency_in_docs + 0.5)
                    / (frequency_in_docs + 0.5)
                )
                length_normalizer = frequency + 1.2 * (
                    0.25 + 0.75 * document_length / average_length
                )
                score += inverse_document_frequency * (frequency * 2.2) / length_normalizer

            if matched_terms == 0:
                continue
            score += 0.75 * matched_terms / len(unique_query_terms)
            normalized_document = " ".join(terms)
            if len(query_terms) > 1 and query_phrase in normalized_document:
                score += 1.5
            ranked.append((score, index, item))

        ranked.sort(key=lambda entry: (-entry[0], entry[1]))
        return [item for _, _, item in ranked[:limit]]

    async def delete_memory(
        self,
        *,
        client_app: str,
        user_id: str,
        memory_id: str,
    ) -> bool:
        """Delete a saved memory only when called by its owning app and user."""
        async with self._connection() as db:
            cursor = await db.execute(
                """
                DELETE FROM memories
                WHERE id = ? AND client_app = ? AND user_id = ?
                """,
                (memory_id, client_app, user_id),
            )
            deleted = cursor.rowcount > 0
            await cursor.close()
            await db.commit()
        return deleted

    async def list_conversations(
        self,
        *,
        client_app: str,
        user_id: str,
        memory_scope: str,
        limit: int = 50,
    ) -> list[dict[str, Any]]:
        """List conversations visible to this app and user, newest first."""
        if limit < 0 or limit > 100:
            raise ValueError("Conversation limit must be between 0 and 100.")
        if memory_scope not in {"app", "shared"}:
            raise ValueError("memory_scope must be 'app' or 'shared'.")
        if limit == 0:
            return []
        if memory_scope == "shared":
            where = "user_id = ? AND (client_app = ? OR memory_scope = 'shared')"
        else:
            where = "user_id = ? AND client_app = ?"
        query = f"""
            SELECT conversation_id,
                   SUM(CASE WHEN role = 'user' THEN 1 ELSE 0 END) AS turn_count,
                   MAX(created_at) AS last_message_at,
                   MAX(id) AS last_id
            FROM messages
            WHERE {where}
            GROUP BY conversation_id
            ORDER BY last_id DESC
            LIMIT ?
        """
        async with self._connection() as db:
            cursor = await db.execute(query, (user_id, client_app, limit))
            rows = await cursor.fetchall()
            await cursor.close()
        return [
            {
                "conversation_id": row[0],
                "turn_count": int(row[1] or 0),
                "last_message_at": row[2],
            }
            for row in rows
        ]

    async def get_conversation_messages(
        self,
        *,
        client_app: str,
        user_id: str,
        conversation_id: str,
        memory_scope: str,
        limit: int = 200,
    ) -> list[dict[str, Any]]:
        """Read one conversation's stored messages, oldest first, with scope checks."""
        if limit < 1 or limit > 500:
            raise ValueError("Message limit must be between 1 and 500.")
        if memory_scope not in {"app", "shared"}:
            raise ValueError("memory_scope must be 'app' or 'shared'.")
        if memory_scope == "shared":
            where = (
                "user_id = ? AND conversation_id = ? "
                "AND (client_app = ? OR memory_scope = 'shared')"
            )
        else:
            where = "user_id = ? AND conversation_id = ? AND client_app = ?"
        query = f"""
            SELECT id, role, content, created_at FROM messages
            WHERE {where}
            ORDER BY id DESC LIMIT ?
        """
        async with self._connection() as db:
            cursor = await db.execute(
                query,
                (user_id, conversation_id, client_app, limit),
            )
            rows = await cursor.fetchall()
            await cursor.close()
        return [
            {
                "id": int(row[0]),
                "role": row[1],
                "content": row[2],
                "created_at": row[3],
            }
            for row in reversed(rows)
        ]

    async def delete_conversation(
        self,
        *,
        client_app: str,
        user_id: str,
        conversation_id: str,
    ) -> int:
        """Delete messages and working summaries this app wrote for one conversation."""
        async with self._connection() as db:
            await db.execute("BEGIN IMMEDIATE")
            await db.execute(
                """
                DELETE FROM working_summaries
                WHERE client_app = ? AND user_id = ? AND conversation_id = ?
                """,
                (client_app, user_id, conversation_id),
            )
            cursor = await db.execute(
                """
                DELETE FROM messages
                WHERE client_app = ? AND user_id = ? AND conversation_id = ?
                """,
                (client_app, user_id, conversation_id),
            )
            deleted = int(cursor.rowcount)
            await cursor.close()
            await db.commit()
        return deleted
