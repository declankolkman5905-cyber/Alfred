"""The agent and tool execution harness.

Python tools are registered with the Rust kernel, and the kernel calls them
back only after Keystone, Aegis and Sentinel have authorized a request naming
that tool. Nothing here can run a registered tool itself or produce a
decision: Python proposes; the kernel decides and dispatches.

Fail-closed rules:
  * A Python tool that raises, or returns something other than bytes, is
    reported to the kernel as a failure, never as success.
  * Unknown status codes from the library raise ``RuntimeError``.
"""

import ctypes
import json
from typing import Optional

from .contracts import ExecuteRequest, ExecutionResult, KernelConfig
from .native import (
    _BUF,
    TOOL_FN,
    ULTRON_ALREADY_EXISTS,
    ULTRON_DENIED,
    ULTRON_OK,
    ULTRON_TOOL_FAILED,
    ToolFunction,
    _call,
    _expect_ok,
    load_library,
)


class Kernel:
    """A native kernel instance. Use as a context manager or call close()."""

    def __init__(self, config: KernelConfig, library: Optional[str] = None) -> None:
        if not isinstance(config, KernelConfig):
            raise TypeError("config must be a KernelConfig")
        self._lib = load_library(library)
        payload = config.model_dump_json().encode()
        err = _BUF()
        err_len = ctypes.c_size_t(0)
        handle = self._lib.ultron_kernel_new(payload, len(payload), ctypes.byref(err), ctypes.byref(err_len))
        message = b""
        if err:
            message = ctypes.string_at(err, err_len.value)
            self._lib.ultron_bytes_free(err, err_len)
        if not handle:
            raise ValueError("kernel configuration rejected: " + message.decode("utf-8", "replace"))
        self._handle = ctypes.c_void_p(handle)
        self._callbacks = []  # keep ctypes trampolines alive

    @property
    def version(self) -> str:
        return self._lib.ultron_version().decode()

    def _h(self) -> ctypes.c_void_p:
        if self._handle is None:
            raise RuntimeError("kernel is closed")
        return self._handle

    def register_tool(self, name: str, fn: ToolFunction) -> None:
        """Registers ``fn(invocation, input) -> bytes``. It runs only after
        the kernel has authorized a request naming this tool."""
        lib = self._lib

        def trampoline(_ctx, inv_ptr, inv_len, in_ptr, in_len, out_ptr):
            try:
                invocation = json.loads(ctypes.string_at(inv_ptr, inv_len))
                data = ctypes.string_at(in_ptr, in_len) if in_len else b""
                result = fn(invocation, data)
                if not isinstance(result, bytes):
                    raise TypeError("tool must return bytes")
                return 0 if lib.ultron_output_write(out_ptr, result, len(result)) == ULTRON_OK else 1
            except BaseException as e:  # noqa: BLE001 - nothing may look like success
                msg = f"{type(e).__name__}: {e}".encode("utf-8", "replace")
                lib.ultron_output_write(out_ptr, msg, len(msg))
                return 1

        cb = TOOL_FN(trampoline)
        code = lib.ultron_register_tool(self._h(), name.encode(), cb, None)
        if code == ULTRON_ALREADY_EXISTS:
            raise ValueError(f"tool {name!r} is already registered")
        if code != ULTRON_OK:
            raise ValueError(f"tool name {name!r} rejected ({code})")
        self._callbacks.append(cb)

    def execute(self, request: ExecuteRequest, input: bytes = b"") -> ExecutionResult:
        if not isinstance(request, ExecuteRequest):
            raise TypeError("request must be an ExecuteRequest")
        if not isinstance(input, bytes):
            raise TypeError("input must be bytes")
        return self.execute_raw(request.model_dump_json().encode(), input)

    def execute_raw(self, request_json: bytes, input: bytes = b"") -> ExecutionResult:
        """Sends request bytes as-is (used by tests to send malformed input)."""
        code, data = _call(
            self._lib, self._lib.ultron_execute, self._h(), request_json, len(request_json), input, len(input)
        )
        if code == ULTRON_OK:
            return ExecutionResult(status="permitted", output=data)
        if code == ULTRON_DENIED:
            return ExecutionResult(status="denied", reason=data.decode("utf-8", "replace"))
        if code == ULTRON_TOOL_FAILED:
            return ExecutionResult(status="tool_failed", reason=data.decode("utf-8", "replace"))
        raise RuntimeError(f"native kernel error {code}: {data.decode('utf-8', 'replace')}")

    def classify(self, action) -> dict:
        payload = action.model_dump_json().encode()
        code, data = _call(self._lib, self._lib.ultron_classify, self._h(), payload, len(payload))
        return json.loads(_expect_ok(code, data, "classify"))

    def revoke(self, token: str) -> None:
        raw = token.encode()
        if self._lib.ultron_revoke_token(self._h(), raw, len(raw)) != ULTRON_OK:
            raise ValueError("not a valid token")

    def close(self) -> None:
        if self._handle is not None:
            self._lib.ultron_kernel_free(self._handle)
            self._handle = None

    def __enter__(self) -> "Kernel":
        return self

    def __exit__(self, *exc) -> None:
        self.close()

    def __del__(self) -> None:  # best effort
        try:
            self.close()
        except Exception:  # noqa: BLE001
            pass
