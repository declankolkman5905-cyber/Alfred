"""Safe, deterministic tools available to the ALFRED agent loop.

Only read-only/local operations are registered here. No shell, filesystem, network,
account, or external-action tools are exposed to model output.
"""
import ast
from datetime import datetime
from decimal import Decimal, DecimalException, InvalidOperation, localcontext
import json
import re
from typing import Any
from zoneinfo import ZoneInfo, ZoneInfoNotFoundError


TOOL_CALL_PATTERN = re.compile(
    r"^<alfred_tool_call>\s*(\{.*\})\s*</alfred_tool_call>$",
    re.DOTALL,
)
MAX_EXPRESSION_LENGTH = 160
MAX_AST_NODES = 64
MAX_ABS_RESULT = Decimal("1e100")


class ToolExecutionError(ValueError):
    """A tool request was invalid or could not be completed."""


class SafeToolRegistry:
    """Parse and execute a tiny allowlist of safe local tools."""

    def parse_call(self, response_text: str) -> dict[str, Any] | None:
        """Recognize a complete tool-call envelope; ordinary prose remains ordinary prose."""
        match = TOOL_CALL_PATTERN.fullmatch(response_text.strip())
        if match is None:
            return None
        try:
            payload = json.loads(match.group(1))
        except json.JSONDecodeError:
            return None
        if not isinstance(payload, dict):
            return None
        return payload

    def execute(
        self,
        call: dict[str, Any],
        *,
        memory_items: list[dict[str, Any]] | None = None,
    ) -> dict[str, Any]:
        """Execute an allowlisted operation after strict argument validation."""
        name = call.get("name")
        arguments = call.get("arguments", {})
        if set(call) != {"name", "arguments"} or not isinstance(name, str) or not isinstance(arguments, dict):
            raise ToolExecutionError("Tool calls must contain only a name and argument object.")

        if name == "calculator":
            if set(arguments) != {"expression"}:
                raise ToolExecutionError("calculator requires exactly one expression argument.")
            expression = arguments["expression"]
            if not isinstance(expression, str):
                raise ToolExecutionError("calculator expression must be a string.")
            return {"tool": name, "result": self._calculate(expression)}

        if name == "current_time":
            if set(arguments) - {"timezone"}:
                raise ToolExecutionError("current_time accepts only an optional timezone.")
            timezone = arguments.get("timezone", "UTC")
            if not isinstance(timezone, str) or len(timezone) > 64:
                raise ToolExecutionError("timezone must be a valid IANA timezone name.")
            return {"tool": name, "result": self._current_time(timezone)}

        if name == "search_memory":
            if set(arguments) != {"query"}:
                raise ToolExecutionError("search_memory requires exactly one query argument.")
            query = arguments["query"]
            if not isinstance(query, str) or not query.strip() or len(query) > 160:
                raise ToolExecutionError("Memory search query must contain 1–160 characters.")
            return {
                "tool": name,
                "results": self._search_memory(query, memory_items or []),
            }

        raise ToolExecutionError("That tool is not available to ALFRED.")

    @staticmethod
    def _calculate(expression: str) -> str:
        """Evaluate arithmetic with a strict AST allowlist; never use eval()."""
        normalized = expression.strip()
        if not normalized or len(normalized) > MAX_EXPRESSION_LENGTH:
            raise ToolExecutionError("Expression is empty or exceeds the allowed length.")
        try:
            root = ast.parse(normalized, mode="eval")
        except SyntaxError as exc:
            raise ToolExecutionError("Expression is not valid arithmetic.") from exc

        nodes = list(ast.walk(root))
        if len(nodes) > MAX_AST_NODES:
            raise ToolExecutionError("Expression is too complex.")

        binary_ops = {
            ast.Add: lambda left, right: left + right,
            ast.Sub: lambda left, right: left - right,
            ast.Mult: lambda left, right: left * right,
            ast.Div: lambda left, right: left / right,
            ast.FloorDiv: lambda left, right: left // right,
            ast.Mod: lambda left, right: left % right,
        }

        def evaluate(node: ast.AST) -> Decimal:
            if isinstance(node, ast.Constant) and isinstance(node.value, (int, float)):
                if isinstance(node.value, bool):
                    raise ToolExecutionError("Boolean values are not arithmetic operands.")
                try:
                    if isinstance(node.value, float):
                        literal = ast.get_source_segment(normalized, node)
                        if literal is None:
                            raise ToolExecutionError("Invalid numeric constant.")
                        number = Decimal(literal.replace("_", ""))
                    else:
                        number = Decimal(str(node.value))
                except (InvalidOperation, ValueError) as exc:
                    raise ToolExecutionError("Invalid numeric constant.") from exc
                if not number.is_finite() or abs(number) > MAX_ABS_RESULT:
                    raise ToolExecutionError("Number is outside the supported range.")
                return number
            if isinstance(node, ast.UnaryOp) and isinstance(node.op, (ast.UAdd, ast.USub)):
                value = evaluate(node.operand)
                return value if isinstance(node.op, ast.UAdd) else -value
            if isinstance(node, ast.BinOp):
                left = evaluate(node.left)
                right = evaluate(node.right)
                if isinstance(node.op, ast.Pow):
                    if right != right.to_integral_value() or abs(right) > 12:
                        raise ToolExecutionError("Exponent must be a whole number between -12 and 12.")
                    if left == 0 and right < 0:
                        raise ToolExecutionError("Zero cannot be raised to a negative power.")
                    result = left ** int(right)
                else:
                    operation = binary_ops.get(type(node.op))
                    if operation is None:
                        raise ToolExecutionError("Only basic arithmetic operators are supported.")
                    try:
                        result = operation(left, right)
                    except (DecimalException, ZeroDivisionError) as exc:
                        raise ToolExecutionError("Arithmetic operation is undefined.") from exc
                if not result.is_finite() or abs(result) > MAX_ABS_RESULT:
                    raise ToolExecutionError("Result is outside the supported range.")
                return result
            raise ToolExecutionError("Only numeric constants and basic arithmetic are supported.")

        try:
            with localcontext() as context:
                context.prec = 40
                result = evaluate(root.body)
        except (DecimalException, OverflowError) as exc:
            raise ToolExecutionError("Could not safely evaluate that expression.") from exc
        rendered = format(result, "f")
        if "." in rendered:
            rendered = rendered.rstrip("0").rstrip(".")
        return rendered or "0"

    @staticmethod
    def _search_memory(query: str, memory_items: list[dict[str, Any]]) -> list[dict[str, str]]:
        """Search only the already-authorized memories supplied for this caller."""
        query_terms = {
            term.casefold()
            for term in re.findall(r"[A-Za-z0-9]{2,}", query)
        }
        matches: list[tuple[int, dict[str, str]]] = []
        for item in memory_items:
            content = item.get("content")
            if not isinstance(content, str):
                continue
            content_terms = {
                term.casefold()
                for term in re.findall(r"[A-Za-z0-9]{2,}", content)
            }
            score = len(query_terms & content_terms)
            if score:
                matches.append((score, {"content": content[:500]}))
        matches.sort(key=lambda result: result[0], reverse=True)
        return [item for _, item in matches[:5]]

    @staticmethod
    def _current_time(timezone_name: str) -> str:
        """Return a timezone-aware local clock reading without network access."""
        try:
            zone = ZoneInfo(timezone_name)
        except (ZoneInfoNotFoundError, ValueError) as exc:
            raise ToolExecutionError("Unknown IANA timezone.") from exc
        return datetime.now(zone).isoformat(timespec="seconds")
