import pytest

from alfred_brain.memory import MemoryStore


@pytest.mark.asyncio
async def test_app_memory_is_isolated_and_shared_memory_is_explicit(tmp_path) -> None:
    store = MemoryStore(str(tmp_path / "memory.db"))
    await store.initialize()

    await store.append_turn(
        client_app="jarvis",
        user_id="user-1",
        conversation_id="conversation-1",
        user_message="Remember this.",
        assistant_message="I have the context.",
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
        "Remember this.",
        "I have the context.",
    ]
    assert ultron_private_context == []
    assert [item["content"] for item in ultron_shared_context] == [
        "Remember this.",
        "I have the context.",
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
    )

    other_user = await store.get_context(
        client_app="alfred",
        user_id="user-2",
        conversation_id="conversation-1",
        memory_scope="app",
        limit=10,
    )
    other_conversation = await store.get_context(
        client_app="alfred",
        user_id="user-1",
        conversation_id="conversation-2",
        memory_scope="app",
        limit=10,
    )

    assert other_user == []
    assert other_conversation == []
