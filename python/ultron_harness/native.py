"""ctypes bridge to the Rust kernel (``libultron_ffi``), the same C ABI the
iPhone app uses: library loading, declarations, status codes and the
stateless calls (canonical encoding, keys, tokens, chess). Running tools is
``executor.py``'s job.

Fail-closed rules:
  * If the native library cannot be loaded, ``load_library`` (and so
    ``Kernel()``) raises ``NativeKernelUnavailable``. There is no Python
    fallback that could authorize anything.
"""

import ctypes
import json
import os
import sys
import threading
from pathlib import Path
from typing import Callable, Dict, Optional, Tuple

from .contracts import IssueRequest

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
