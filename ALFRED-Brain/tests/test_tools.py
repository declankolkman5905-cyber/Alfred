"""Tests for ALFRED's local tool allowlist."""
import pytest

from alfred_brain.tools import SafeToolRegistry, ToolExecutionError


def test_calculator_handles_basic_arithmetic_without_eval():
    tools = SafeToolRegistry()
    result = tools.execute({
        "name": "calculator",
        "arguments": {"expression": "(18 * 4) / 3"},
    })
    assert result == {"tool": "calculator", "result": "24"}


@pytest.mark.parametrize(
    "expression, expected",
    [
        ("100 + 25", "125"),
        ("2 ** 8", "256"),
        ("-12 / 4", "-3"),
        ("7 % 4", "3"),
        ("1.25 * 4", "5"),
    ],
)
def test_calculator_supported_expressions(expression, expected):
    result = SafeToolRegistry().execute({
        "name": "calculator",
        "arguments": {"expression": expression},
    })
    assert result["result"] == expected


@pytest.mark.parametrize(
    "expression",
    [
        "__import__('os').system('id')",
        "open('/etc/passwd').read()",
        "2 ** 1000",
        "1 / 0",
        "True + 1",
        "x + 1",
    ],
)
def test_calculator_rejects_unsafe_or_undefined_expressions(expression):
    with pytest.raises(ToolExecutionError):
        SafeToolRegistry().execute({
            "name": "calculator",
            "arguments": {"expression": expression},
        })


def test_current_time_returns_timezone_aware_timestamp():
    result = SafeToolRegistry().execute({
        "name": "current_time",
        "arguments": {"timezone": "America/New_York"},
    })
    assert result["tool"] == "current_time"
    assert "T" in result["result"]
    assert result["result"].endswith("-05:00") or result["result"].endswith("-04:00")


def test_current_time_rejects_unknown_timezone():
    with pytest.raises(ToolExecutionError, match="Unknown IANA timezone"):
        SafeToolRegistry().execute({
            "name": "current_time",
            "arguments": {"timezone": "Not/A_Real_Zone"},
        })


def test_search_memory_only_uses_supplied_authorized_memories():
    memories = [
        {"content": "The user's preferred colour is blue."},
        {"content": "The user likes concise technical explanations."},
    ]
    result = SafeToolRegistry().execute(
        {"name": "search_memory", "arguments": {"query": "preferred colour"}},
        memory_items=memories,
    )
    assert result["results"] == [{"content": "The user's preferred colour is blue."}]


def test_unknown_tools_and_extra_calculator_arguments_are_rejected():
    tools = SafeToolRegistry()
    with pytest.raises(ToolExecutionError):
        tools.execute({"name": "shell", "arguments": {"command": "pwd"}})
    with pytest.raises(ToolExecutionError):
        tools.execute({
            "name": "calculator",
            "arguments": {"expression": "1 + 1", "precision": 999},
        })


def test_tool_parser_requires_a_complete_json_envelope():
    tools = SafeToolRegistry()
    call = tools.parse_call(
        '<alfred_tool_call>{"name":"calculator","arguments":{"expression":"2+2"}}</alfred_tool_call>'
    )
    assert call == {"name": "calculator", "arguments": {"expression": "2+2"}}
    assert tools.parse_call("The answer is 4.") is None
    assert tools.parse_call(
        '<alfred_tool_call>{"name":"shell"}</alfred_tool_call> extra'
    ) is None


def test_calculator_preserves_high_precision_decimal_results():
    expression = "1.123456789012345678901234567890123456789 + 0"
    result = SafeToolRegistry().execute({
        "name": "calculator",
        "arguments": {"expression": expression},
    })
    assert result["result"] == "1.123456789012345678901234567890123456789"
