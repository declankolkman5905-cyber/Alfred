"""ctypes bridge to the Rust kernel (``libultron_ffi``), the same C ABI the
iPhone app uses.

Fail-closed rules:
  * If the native library cannot be loaded, ``Kernel()`` raises
    ``NativeKernelUnavailable``. There is no Python fallback that could
    authorize anything.
  * A Python tool that raises, or returns something other than bytes, is
    reported to the kernel as a failure, never as success.
  * Unknown status codes from the library raise ``RuntimeError``.
"""

import ctypes
import json
import os
import sys
import threading
from pathlib import Path
from typing import Callable, Dict, Optional, Tuple

from .contracts import ExecuteRequest, ExecutionResult, IssueRequest, KernelConfig

ULTRON_OK = 0
ULTRON_DENIED = 1
ULTRON_TOOL_FAILED = 2
ULTRON_INVALID_ARGUMENT = 3
ULTRON_INTERNAL_ERROR = 4
ULTRON_ALREADY_EXISTS = 5
ULTRON_LIMIT_EXCEEDED = 6

_BUF = ctypes.POINTER(ctypes.c_uint8)
TOOL_FN = ctypes.CFUNCTYPE(
    ctypes.c_int32, ctypes.c_void_p, _BUF, ctypes.c_size_t, _BUF, ctypes.c_size_t, ctypes.c_void_p
)

ToolFunction = Callable[[dict, bytes], bytes]


class NativeKernelUnavailable(RuntimeError):
    """The Rust kernel library could not be loaded. Nothing will run."""


def _library_name() -> str:
    if sys.platform == "darwin":
        return "libultron_ffi.dylib"
    if sys.platform == "win32":
        return "ultron_ffi.dll"
    return "libultron_ffi.so"


def _candidates(explicit: Optional[str]):
    if explicit:
        yield Path(explicit)
        return
    env = os.environ.get("ULTRON_KERNEL_LIB")
    if env:
        yield Path(env)
        return
    root = Path(__file__).resolve().parents[2]
    for profile in ("release", "debug"):
        yield root / "target" / profile / _library_name()


_lock = threading.Lock()
_loaded: Dict[str, ctypes.CDLL] = {}


def load_library(path: Optional[str] = None) -> ctypes.CDLL:
    tried = []
    for candidate in _candidates(path):
        tried.append(str(candidate))
        if not candidate.is_file():
            continue
        key = str(candidate.resolve())
        with _lock:
            if key not in _loaded:
                try:
                    lib = ctypes.CDLL(key)
                except OSError as e:
                    raise NativeKernelUnavailable(f"cannot load {key}: {e}") from None
                _declare(lib)
                _loaded[key] = lib
            return _loaded[key]
    raise NativeKernelUnavailable(
        "ULTRON native kernel not found (tried: " + ", ".join(tried) + "). "
        "Build it with `cargo build --release -p ultron-ffi` or set ULTRON_KERNEL_LIB."
    )


def _declare(lib: ctypes.CDLL) -> None:
    out = [ctypes.POINTER(_BUF), ctypes.POINTER(ctypes.c_size_t)]
    lib.ultron_version.restype = ctypes.c_char_p
    lib.ultron_version.argtypes = []
    lib.ultron_kernel_new.restype = ctypes.c_void_p
    lib.ultron_kernel_new.argtypes = [ctypes.c_char_p, ctypes.c_size_t] + out
    lib.ultron_kernel_free.restype = None
    lib.ultron_kernel_free.argtypes = [ctypes.c_void_p]
    lib.ultron_register_tool.restype = ctypes.c_int32
    lib.ultron_register_tool.argtypes = [ctypes.c_void_p, ctypes.c_char_p, TOOL_FN, ctypes.c_void_p]
    lib.ultron_output_write.restype = ctypes.c_int32
    lib.ultron_output_write.argtypes = [ctypes.c_void_p, ctypes.c_char_p, ctypes.c_size_t]
    lib.ultron_execute.restype = ctypes.c_int32
    lib.ultron_execute.argtypes = [
        ctypes.c_void_p, ctypes.c_char_p, ctypes.c_size_t, ctypes.c_char_p, ctypes.c_size_t
    ] + out
    lib.ultron_classify.restype = ctypes.c_int32
    lib.ultron_classify.argtypes = [ctypes.c_void_p, ctypes.c_char_p, ctypes.c_size_t] + out
    lib.ultron_revoke_token.restype = ctypes.c_int32
    lib.ultron_revoke_token.argtypes = [ctypes.c_void_p, ctypes.c_char_p, ctypes.c_size_t]
    lib.ultron_canonical_resource.restype = ctypes.c_int32
    lib.ultron_canonical_resource.argtypes = [ctypes.c_char_p, ctypes.c_size_t] + out
    lib.ultron_generate_seed.restype = ctypes.c_int32
    lib.ultron_generate_seed.argtypes = [ctypes.c_char_p]
    lib.ultron_public_key.restype = ctypes.c_int32
    lib.ultron_public_key.argtypes = [ctypes.c_char_p, ctypes.c_char_p]
    lib.ultron_issue_token.restype = ctypes.c_int32
    lib.ultron_issue_token.argtypes = [ctypes.c_char_p, ctypes.c_char_p, ctypes.c_size_t] + out
    lib.ultron_chess_solve.restype = ctypes.c_int32
    lib.ultron_chess_solve.argtypes = [
        ctypes.c_char_p, ctypes.c_size_t, ctypes.c_uint8, ctypes.c_uint64
    ] + out
    lib.ultron_bytes_free.restype = None
    lib.ultron_bytes_free.argtypes = [_BUF, ctypes.c_size_t]


def _call(lib: ctypes.CDLL, fn, *args) -> Tuple[int, bytes]:
    out = _BUF()
    out_len = ctypes.c_size_t(0)
    code = fn(*args, ctypes.byref(out), ctypes.byref(out_len))
    data = b""
    if out:
        data = ctypes.string_at(out, out_len.value)
        lib.ultron_bytes_free(out, out_len)
    return code, data


def _expect_ok(code: int, data: bytes, what: str) -> bytes:
    if code == ULTRON_OK:
        return data
    raise ValueError(f"{what} failed ({code}): {data.decode('utf-8', 'replace')}")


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


def canonical_resource_native(resource_json: bytes, library: Optional[str] = None) -> Tuple[int, bytes]:
    lib = load_library(library)
    return _call(lib, lib.ultron_canonical_resource, resource_json, len(resource_json))


def generate_seed(library: Optional[str] = None) -> bytes:
    lib = load_library(library)
    buf = ctypes.create_string_buffer(32)
    if lib.ultron_generate_seed(buf) != ULTRON_OK:
        raise RuntimeError("randomness unavailable")
    return buf.raw


def public_key(seed: bytes, library: Optional[str] = None) -> bytes:
    if len(seed) != 32:
        raise ValueError("seed must be 32 bytes")
    lib = load_library(library)
    buf = ctypes.create_string_buffer(32)
    if lib.ultron_public_key(seed, buf) != ULTRON_OK:
        raise ValueError("invalid seed")
    return buf.raw


def issue_token(seed: bytes, request: IssueRequest, library: Optional[str] = None) -> str:
    """Owner-side helper (development and tests). On iPhone the seed lives in
    the Keychain behind Face ID."""
    if len(seed) != 32:
        raise ValueError("seed must be 32 bytes")
    lib = load_library(library)
    payload = request.model_dump_json().encode()
    code, data = _call(lib, lib.ultron_issue_token, seed, payload, len(payload))
    return _expect_ok(code, data, "issue_token").decode()


def chess_solve(fen: str, max_moves: int = 5, node_budget: int = 50_000_000, library: Optional[str] = None) -> dict:
    lib = load_library(library)
    raw = fen.encode()
    code, data = _call(lib, lib.ultron_chess_solve, raw, len(raw), max(1, min(max_moves, 10)), node_budget)
    return json.loads(_expect_ok(code, data, "chess_solve"))
