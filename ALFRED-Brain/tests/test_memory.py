import asyncio
from datetime import datetime, timezone
import sqlite3

import pytest
import aiosqlite

from alfred_brain.memory import MemoryStore, compact_working_summary


@pytest.mark.asyncio
async def test_shared_reads_do_not_expose_turns_written_as_private(tmp_path) -> None:
    store = MemoryStore(str(tmp_path / "memory.db"))
    await store.initialize()

    await store.append_turn(
        client_app="jarvis",
        user_id="user-1",
        conversation_id="conversation-1",
        user_message="Keep this private.",
        assistant_message="This turn is app-scoped.",
        memory_scope="app",
    )

    jarvis_context = await store.get_context(
        client_app="jarvis",
        user_id="user-1",
        conversation_id="conversation-1",
        memory_scope="app",
        limit=10,
    )
    ultron_private_context = await store.get_context(
        client_app="ultron",
        user_id="user-1",
        conversation_id="conversation-1",
        memory_scope="app",
        limit=10,
    )
    ultron_shared_context = await store.get_context(
        client_app="ultron",
        user_id="user-1",
        conversation_id="conversation-1",
        memory_scope="shared",
        limit=10,
    )

    assert [item["content"] for item in jarvis_context] == [
        "Keep this private.",
        "This turn is app-scoped.",
    ]
    assert ultron_private_context == []
    assert ultron_shared_context == []


@pytest.mark.asyncio
async def test_shared_memory_requires_writer_and_reader_opt_in(tmp_path) -> None:
    store = MemoryStore(str(tmp_path / "memory.db"))
    await store.initialize()

    await store.append_turn(
        client_app="jarvis",
        user_id="user-1",
        conversation_id="conversation-1",
        user_message="Private note.",
        assistant_message="Private response.",
        memory_scope="app",
    )
    await store.append_turn(
        client_app="jarvis",
        user_id="user-1",
        conversation_id="conversation-1",
        user_message="Share this note.",
        assistant_message="This turn is shared.",
        memory_scope="shared",
    )

    ultron_shared_context = await store.get_context(
        client_app="ultron",
        user_id="user-1",
        conversation_id="conversation-1",
        memory_scope="shared",
        limit=10,
    )
    ultron_private_context = await store.get_context(
        client_app="ultron",
        user_id="user-1",
        conversation_id="conversation-1",
        memory_scope="app",
        limit=10,
    )
    jarvis_shared_context = await store.get_context(
        client_app="jarvis",
        user_id="user-1",
        conversation_id="conversation-1",
        memory_scope="shared",
        limit=10,
    )

    assert [item["content"] for item in ultron_shared_context] == [
        "Share this note.",
        "This turn is shared.",
    ]
    assert ultron_private_context == []
    assert [item["content"] for item in jarvis_shared_context] == [
        "Private note.",
        "Private response.",
        "Share this note.",
        "This turn is shared.",
    ]


@pytest.mark.asyncio
async def test_memory_is_separated_by_user_and_conversation(tmp_path) -> None:
    store = MemoryStore(str(tmp_path / "memory.db"))
    await store.initialize()
    await store.append_turn(
        client_app="alfred",
        user_id="user-1",
        conversation_id="conversation-1",
        user_message="Private context.",
        assistant_message="Private reply.",
        memory_scope="app",
    )

    other_user = await store.get_context(
        client_app="alfred",
        user_id="user-2",
        conversation_id="conversation-1",
        memory_scope="shared",
        limit=10,
    )
    other_conversation = await store.get_context(
        client_app="alfred",
        user_id="user-1",
        conversation_id="conversation-2",
        memory_scope="shared",
        limit=10,
    )

    assert other_user == []
    assert other_conversation == []


@pytest.mark.asyncio
async def test_legacy_database_rows_remain_private_after_migration(tmp_path) -> None:
    database = str(tmp_path / "legacy.db")
    async with aiosqlite.connect(database) as db:
        await db.execute(
            """
            CREATE TABLE messages (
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
            INSERT INTO messages (client_app, user_id, conversation_id, role, content)
            VALUES ('jarvis', 'user-1', 'conversation-1', 'user', 'Legacy private turn')
            """
        )
        await db.commit()

    store = MemoryStore(database)
    await store.initialize()
    context = await store.get_context(
        client_app="ultron",
        user_id="user-1",
        conversation_id="conversation-1",
        memory_scope="shared",
        limit=10,
    )

    assert context == []


@pytest.mark.asyncio
async def test_gemini_provider_data_is_retained_for_stateless_replay(tmp_path) -> None:
    store = MemoryStore(str(tmp_path / "provider-data.db"))
    await store.initialize()
    steps = [
        {"type": "thought", "signature": "opaque-signature"},
        {"type": "model_output", "content": [{"type": "text", "text": "Prior reply"}]},
    ]
    await store.append_turn(
        client_app="alfred",
        user_id="user-1",
        conversation_id="conversation-1",
        user_message="Prior question",
        assistant_message="Prior reply",
        memory_scope="app",
        provider_data={"gemini_interaction_steps": steps},
    )
    history = await store.get_context(
        client_app="alfred",
        user_id="user-1",
        conversation_id="conversation-1",
        memory_scope="app",
        limit=10,
    )
    assert history[-1]["provider_data"]["gemini_interaction_steps"] == steps
    await store.close()


@pytest.mark.asyncio
async def test_memory_store_supports_in_memory_database() -> None:
    store = MemoryStore(":memory:")
    await store.initialize()
    await store.append_turn(
        client_app="alfred",
        user_id="user-1",
        conversation_id="conversation-1",
        user_message="In-memory question",
        assistant_message="In-memory response",
        memory_scope="app",
    )
    history = await store.get_context(
        client_app="alfred",
        user_id="user-1",
        conversation_id="conversation-1",
        memory_scope="app",
        limit=10,
    )
    assert [item["content"] for item in history] == [
        "In-memory question",
        "In-memory response",
    ]
    await store.close()


@pytest.mark.asyncio
async def test_concurrent_initialization_serializes_schema_migrations(tmp_path) -> None:
    database = str(tmp_path / "concurrent-init.db")
    first = MemoryStore(database)
    second = MemoryStore(database)

    await asyncio.gather(first.initialize(), second.initialize())
    await first.append_turn(
        client_app="alfred",
        user_id="user-1",
        conversation_id="conversation-1",
        user_message="It initialized.",
        assistant_message="Yes.",
        memory_scope="app",
    )
    history = await second.get_context(
        client_app="alfred",
        user_id="user-1",
        conversation_id="conversation-1",
        memory_scope="app",
        limit=10,
    )
    assert history
    await first.close()
    await second.close()


@pytest.mark.asyncio
async def test_context_window_never_starts_with_assistant(tmp_path) -> None:
    store = MemoryStore(str(tmp_path / "context-window.db"))
    await store.initialize()
    for index in range(3):
        await store.append_turn(
            client_app="alfred",
            user_id="user-1",
            conversation_id="conversation-1",
            user_message=f"Question {index}",
            assistant_message=f"Answer {index}",
            memory_scope="app",
        )

    context = await store.get_context(
        client_app="alfred",
        user_id="user-1",
        conversation_id="conversation-1",
        memory_scope="app",
        limit=3,
    )
    assert [item["role"] for item in context] == ["user", "assistant"]
    assert [item["content"] for item in context] == ["Question 2", "Answer 2"]
    await store.close()


@pytest.mark.asyncio
async def test_database_file_permissions_are_private(tmp_path) -> None:
    import os
    import stat

    if os.name != "posix":
        pytest.skip("POSIX file permissions are not available.")
    database = tmp_path / "private.db"
    store = MemoryStore(str(database))
    await store.initialize()
    assert stat.S_IMODE(database.stat().st_mode) == 0o600
    await store.close()



@pytest.mark.asyncio
async def test_context_limit_is_bounded(tmp_path) -> None:
    store = MemoryStore(str(tmp_path / "bounded-context.db"))
    await store.initialize()
    for invalid_limit in (-1, 101):
        with pytest.raises(ValueError, match="between 0 and 100"):
            await store.get_context(
                client_app="alfred",
                user_id="user-1",
                conversation_id="conversation-1",
                memory_scope="app",
                limit=invalid_limit,
            )
    await store.close()


@pytest.mark.asyncio
async def test_saved_memories_are_app_isolated_and_shared_requires_opt_in(tmp_path) -> None:
    store = MemoryStore(str(tmp_path / "saved-memories.db"))
    await store.initialize()

    private = await store.add_memory(
        client_app="jarvis",
        user_id="user-1",
        content="Keep the private project note.",
        memory_scope="app",
    )
    shared = await store.add_memory(
        client_app="jarvis",
        user_id="user-1",
        content="The user approved sharing this preference.",
        memory_scope="shared",
    )

    jarvis_private = await store.get_memories(
        client_app="jarvis",
        user_id="user-1",
        memory_scope="app",
    )
    ultron_private = await store.get_memories(
        client_app="ultron",
        user_id="user-1",
        memory_scope="app",
    )
    ultron_shared = await store.get_memories(
        client_app="ultron",
        user_id="user-1",
        memory_scope="shared",
    )

    assert {item["id"] for item in jarvis_private} == {private["id"], shared["id"]}
    assert ultron_private == []
    assert [item["id"] for item in ultron_shared] == [shared["id"]]
    await store.close()


@pytest.mark.asyncio
async def test_saved_memories_are_separated_by_user_and_delete_is_owner_only(tmp_path) -> None:
    store = MemoryStore(str(tmp_path / "saved-memory-ownership.db"))
    await store.initialize()
    saved = await store.add_memory(
        client_app="jarvis",
        user_id="user-1",
        content="A private memory.",
        memory_scope="app",
    )

    other_user = await store.get_memories(
        client_app="jarvis",
        user_id="user-2",
        memory_scope="shared",
    )
    other_app_delete = await store.delete_memory(
        client_app="ultron",
        user_id="user-1",
        memory_id=saved["id"],
    )
    owner_delete = await store.delete_memory(
        client_app="jarvis",
        user_id="user-1",
        memory_id=saved["id"],
    )

    assert other_user == []
    assert other_app_delete is False
    assert owner_delete is True
    assert await store.get_memories(
        client_app="jarvis",
        user_id="user-1",
        memory_scope="app",
    ) == []
    await store.close()


@pytest.mark.asyncio
async def test_saved_memory_validation_and_per_app_user_limit(tmp_path) -> None:
    store = MemoryStore(str(tmp_path / "saved-memory-limits.db"))
    await store.initialize()

    with pytest.raises(ValueError, match="between 1 and 2000"):
        await store.add_memory(
            client_app="jarvis",
            user_id="user-1",
            content="   ",
            memory_scope="app",
        )
    with pytest.raises(ValueError, match="between 1 and 2000"):
        await store.add_memory(
            client_app="jarvis",
            user_id="user-1",
            content="x" * 2001,
            memory_scope="app",
        )

    for index in range(100):
        await store.add_memory(
            client_app="jarvis",
            user_id="user-1",
            content=f"Saved note {index}",
            memory_scope="app",
        )
    with pytest.raises(ValueError, match="limit"):
        await store.add_memory(
            client_app="jarvis",
            user_id="user-1",
            content="One too many.",
            memory_scope="app",
        )
    await store.close()



@pytest.mark.asyncio
async def test_monthly_cloud_request_budget_is_atomic_and_persistent(tmp_path) -> None:
    store = MemoryStore(str(tmp_path / "provider-usage.db"))
    await store.initialize()

    results = await asyncio.gather(
        *[
            store.reserve_provider_call(provider="gemini", monthly_limit=5)
            for _ in range(12)
        ]
    )
    assert sum(results) == 5
    assert await store.reserve_provider_call(provider="gemini", monthly_limit=5) is False
    assert await store.get_provider_usage() == {"gemini": 5, "anthropic": 0, "openai": 0}
    await store.close()


@pytest.mark.asyncio
async def test_zero_cloud_request_budget_blocks_every_reservation(tmp_path) -> None:
    store = MemoryStore(str(tmp_path / "zero-provider-usage.db"))
    await store.initialize()

    assert await store.reserve_provider_call(provider="gemini", monthly_limit=0) is False
    assert await store.reserve_provider_call(provider="anthropic", monthly_limit=0) is False
    assert await store.reserve_provider_call(provider="openai", monthly_limit=0) is False
    assert await store.get_provider_usage() == {"gemini": 0, "anthropic": 0, "openai": 0}
    await store.close()


@pytest.mark.asyncio
async def test_openai_request_budget_is_atomic_and_persistent(tmp_path) -> None:
    store = MemoryStore(str(tmp_path / "openai-usage.db"))
    await store.initialize()

    results = await asyncio.gather(
        *[
            store.reserve_provider_call(provider="openai", monthly_limit=3)
            for _ in range(8)
        ]
    )
    assert sum(results) == 3
    assert await store.reserve_provider_call(provider="openai", monthly_limit=3) is False
    assert (await store.get_provider_usage())["openai"] == 3
    await store.close()


@pytest.mark.asyncio
async def test_legacy_usage_ledger_migrates_to_allow_openai(tmp_path) -> None:
    database_path = tmp_path / "legacy-usage.db"
    connection = sqlite3.connect(database_path)
    connection.execute(
        """
        CREATE TABLE provider_usage (
            provider TEXT NOT NULL CHECK (provider IN ('gemini', 'anthropic')),
            month_utc TEXT NOT NULL,
            request_count INTEGER NOT NULL DEFAULT 0 CHECK (request_count >= 0),
            PRIMARY KEY (provider, month_utc)
        )
        """
    )
    month_utc = datetime.now(timezone.utc).strftime("%Y-%m")
    connection.execute(
        "INSERT INTO provider_usage (provider, month_utc, request_count) VALUES (?, ?, ?)",
        ("gemini", month_utc, 4),
    )
    connection.commit()
    connection.close()

    store = MemoryStore(str(database_path))
    await store.initialize()
    assert await store.get_provider_usage() == {"gemini": 4, "anthropic": 0, "openai": 0}
    assert await store.reserve_provider_call(provider="openai", monthly_limit=1) is True
    assert await store.reserve_provider_call(provider="openai", monthly_limit=1) is False
    assert (await store.get_provider_usage())["openai"] == 1
    await store.close()


@pytest.mark.asyncio
async def test_retrieve_memories_matches_common_word_inflections(tmp_path) -> None:
    store = MemoryStore(str(tmp_path / "ranked-memory-stems.db"))
    await store.initialize()

    preference = await store.add_memory(
        client_app="alfred",
        user_id="user-1",
        content="The user prefers concise technical summaries.",
        memory_scope="app",
    )
    await store.add_memory(
        client_app="alfred",
        user_id="user-1",
        content="The user plans weekend hiking trips.",
        memory_scope="app",
    )

    retrieved = await store.retrieve_memories(
        client_app="alfred",
        user_id="user-1",
        memory_scope="app",
        query="summarize",
        limit=5,
    )

    assert [item["id"] for item in retrieved] == [preference["id"]]
    await store.close()


@pytest.mark.asyncio
async def test_retrieve_memories_ranks_request_relevance_over_recency(tmp_path) -> None:
    store = MemoryStore(str(tmp_path / "ranked-memories.db"))
    await store.initialize()

    relevant = await store.add_memory(
        client_app="alfred",
        user_id="user-1",
        content="I prefer concise technical explanations with practical implementation examples.",
        memory_scope="app",
    )
    await store.add_memory(
        client_app="alfred",
        user_id="user-1",
        content="I enjoy weekend hiking trips and trying new coffee shops.",
        memory_scope="app",
    )

    retrieved = await store.retrieve_memories(
        client_app="alfred",
        user_id="user-1",
        memory_scope="app",
        query="technical explanations",
        limit=1,
    )

    assert [item["id"] for item in retrieved] == [relevant["id"]]
    await store.close()


@pytest.mark.asyncio
async def test_retrieve_memories_preserves_app_and_shared_scope_boundaries(tmp_path) -> None:
    store = MemoryStore(str(tmp_path / "ranked-memory-scopes.db"))
    await store.initialize()

    private = await store.add_memory(
        client_app="jarvis",
        user_id="user-1",
        content="The private project codename is Cedar.",
        memory_scope="app",
    )
    shared = await store.add_memory(
        client_app="jarvis",
        user_id="user-1",
        content="The user approved sharing the preferred coding language: Python.",
        memory_scope="shared",
    )

    app_results = await store.retrieve_memories(
        client_app="ultron",
        user_id="user-1",
        memory_scope="app",
        query="project codename Cedar",
        limit=10,
    )
    shared_results = await store.retrieve_memories(
        client_app="ultron",
        user_id="user-1",
        memory_scope="shared",
        query="preferred coding language Python",
        limit=10,
    )

    assert app_results == []
    assert [item["id"] for item in shared_results] == [shared["id"]]
    assert private["id"] not in {item["id"] for item in shared_results}
    await store.close()


@pytest.mark.asyncio
async def test_retrieve_memories_empty_query_uses_recency_and_unmatched_query_returns_none(
    tmp_path,
) -> None:
    store = MemoryStore(str(tmp_path / "ranked-memory-fallback.db"))
    await store.initialize()

    older = await store.add_memory(
        client_app="alfred",
        user_id="user-1",
        content="A note about keyboard shortcuts.",
        memory_scope="app",
    )
    newer = await store.add_memory(
        client_app="alfred",
        user_id="user-1",
        content="A note about gardening.",
        memory_scope="app",
    )

    expected_recent = await store.get_memories(
        client_app="alfred",
        user_id="user-1",
        memory_scope="app",
        limit=1,
    )
    with pytest.raises(ValueError, match="memory_scope"):
        await store.retrieve_memories(
            client_app="alfred",
            user_id="user-1",
            memory_scope="invalid",
            query="",
            limit=0,
        )

    recent = await store.retrieve_memories(
        client_app="alfred",
        user_id="user-1",
        memory_scope="app",
        query="",
        limit=1,
    )
    unmatched = await store.retrieve_memories(
        client_app="alfred",
        user_id="user-1",
        memory_scope="app",
        query="spaceship astrophysics",
        limit=10,
    )

    assert recent == expected_recent
    assert unmatched == []
    assert older["id"] != newer["id"]
    await store.close()


def test_compact_working_summary_is_bounded_extractive_and_filters_obvious_credentials() -> None:
    summary = compact_working_summary(
        "",
        (
            "Our project needs a strict zero-dollar budget. "
            "Please keep the local model small. API_KEY=secret-value"
        ),
        "Next step: persist compact working context in SQLite. "
        "Do not enable paid cloud services.",
    )

    assert len(summary) <= 2_400
    assert "User: Our project needs a strict zero-dollar budget." in summary
    assert "ALFRED: Next step: persist compact working context in SQLite." in summary
    assert "secret-value" not in summary


@pytest.mark.asyncio
async def test_working_summary_is_persistent_and_isolated_by_app_user_conversation_and_scope(
    tmp_path,
) -> None:
    database = str(tmp_path / "working-summaries.db")
    store = MemoryStore(database)
    await store.initialize()

    saved = await store.update_working_summary(
        client_app="jarvis",
        user_id="user-1",
        conversation_id="conversation-1",
        memory_scope="app",
        user_message="I prefer short technical explanations.",
        assistant_message="I will keep the explanation concise.",
    )
    assert "short technical explanations" in saved

    same_scope = await store.get_working_summary(
        client_app="jarvis",
        user_id="user-1",
        conversation_id="conversation-1",
        memory_scope="app",
    )
    other_app = await store.get_working_summary(
        client_app="ultron",
        user_id="user-1",
        conversation_id="conversation-1",
        memory_scope="app",
    )
    other_user = await store.get_working_summary(
        client_app="jarvis",
        user_id="user-2",
        conversation_id="conversation-1",
        memory_scope="app",
    )
    other_conversation = await store.get_working_summary(
        client_app="jarvis",
        user_id="user-1",
        conversation_id="conversation-2",
        memory_scope="app",
    )
    other_scope = await store.get_working_summary(
        client_app="jarvis",
        user_id="user-1",
        conversation_id="conversation-1",
        memory_scope="shared",
    )

    assert same_scope == saved
    assert other_app == ""
    assert other_user == ""
    assert other_conversation == ""
    assert other_scope == ""
    await store.close()

    reopened = MemoryStore(database)
    await reopened.initialize()
    persisted = await reopened.get_working_summary(
        client_app="jarvis",
        user_id="user-1",
        conversation_id="conversation-1",
        memory_scope="app",
    )
    assert persisted == saved
    await reopened.close()
