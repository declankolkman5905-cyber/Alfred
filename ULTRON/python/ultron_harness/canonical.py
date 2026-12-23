"""Canonical resource and action encoding, byte-identical to Rust's
``rosetta`` module. The fixed vectors in ``testvectors/`` pin both.

    FILE    = 0x01 || u64_be(len) || UTF8(path)
    NETWORK = 0x02 || u64_be(len) || UTF8(host) || u16_be(port)
    PROCESS = 0x03 || u64_be(len) || UTF8(executable)

Values are validated, never normalized: NFC and NFD spellings of a path are
different identities, and uppercase hosts are rejected rather than folded.
Check order matches Rust so both report the same error code.
"""

import hashlib
import struct
from typing import Any, Mapping, Sequence

TAG_FILE = 0x01
TAG_NETWORK = 0x02
TAG_PROCESS = 0x03
MAX_PATH_BYTES = 4096
MAX_HOST_BYTES = 253
MAX_LABEL_BYTES = 63
MAX_PROCESS_ARGS = 64
MAX_ARG_BYTES = 4096

OPERATIONS = {"read": 1, "write": 2, "delete": 3, "connect": 4, "execute": 5}
WRITE_MODES = {"create_new": 1, "overwrite": 2, "append": 3}


class CanonicalError(ValueError):
    """A value that has no canonical identity. ``code`` matches Rust."""

    def __init__(self, code: str) -> None:
        super().__init__(code)
        self.code = code


def _utf8(value: str) -> bytes:
    if not isinstance(value, str):
        raise CanonicalError("not_a_string")
    try:
        return value.encode("utf-8")
    except UnicodeEncodeError:  # lone surrogates
        raise CanonicalError("invalid_utf8") from None


def is_forbidden_control(ch: str) -> bool:
    code = ord(ch)
    return code <= 0x1F or 0x7F <= code <= 0x9F


def validate_absolute_path(path: str) -> bytes:
    """Order: empty, too long, control character, not absolute."""
    raw = _utf8(path)
    if not raw:
        raise CanonicalError("empty_value")
    if len(raw) > MAX_PATH_BYTES:
        raise CanonicalError("too_long")
    if any(is_forbidden_control(c) for c in path):
        raise CanonicalError("control_character")
    if not path.startswith("/"):
        raise CanonicalError("not_absolute")
    return raw


_HOST_CHARS = frozenset("abcdefghijklmnopqrstuvwxyz0123456789-.")


def validate_host(host: str) -> bytes:
    """Order: empty, too long, character set, labels, strict IPv4."""
    raw = _utf8(host)
    if not raw:
        raise CanonicalError("empty_value")
    if len(raw) > MAX_HOST_BYTES:
        raise CanonicalError("too_long")
    if not all(c in _HOST_CHARS for c in host):
        raise CanonicalError("invalid_host_character")
    labels = host.split(".")
    for label in labels:
        if not label or len(label) > MAX_LABEL_BYTES or label.startswith("-") or label.endswith("-"):
            raise CanonicalError("invalid_host_label")
    if labels[-1].isdigit():
        if len(labels) != 4:
            raise CanonicalError("invalid_ipv4_literal")
        for label in labels:
            if not label.isdigit() or len(label) > 3 or (len(label) > 1 and label.startswith("0")):
                raise CanonicalError("invalid_ipv4_literal")
            if int(label) > 255:
                raise CanonicalError("invalid_ipv4_literal")
    return raw


def _frame(tag: int, raw: bytes, suffix: bytes = b"") -> bytes:
    return bytes([tag]) + struct.pack(">Q", len(raw)) + raw + suffix


def resource_bytes(resource: Mapping[str, Any]) -> bytes:
    """Canonical bytes of a resource given as a mapping (or model dump)."""
    kind = resource.get("kind")
    if kind == "file":
        return _frame(TAG_FILE, validate_absolute_path(resource["path"]))
    if kind == "network":
        raw = validate_host(resource["host"])
        port = resource["port"]
        if isinstance(port, bool) or not isinstance(port, int) or not 0 <= port <= 0xFFFF:
            raise CanonicalError("invalid_port")
        if port == 0:
            raise CanonicalError("invalid_port")
        return _frame(TAG_NETWORK, raw, struct.pack(">H", port))
    if kind == "process":
        return _frame(TAG_PROCESS, validate_absolute_path(resource["executable"]))
    raise CanonicalError("unknown_kind")


def resource_hash(resource: Mapping[str, Any]) -> bytes:
    return hashlib.sha256(resource_bytes(resource)).digest()


_ACTION_SHAPE = {
    "file_read": ("read", "file", "path"),
    "file_write": ("write", "file", "path"),
    "file_delete": ("delete", "file", "path"),
    "network_connect": ("connect", "network", None),
    "process_execute": ("execute", "process", "executable"),
}


def action_resource(action: Mapping[str, Any]) -> dict:
    kind = action.get("kind")
    if kind not in _ACTION_SHAPE:
        raise CanonicalError("unknown_kind")
    _, rkind, field = _ACTION_SHAPE[kind]
    if rkind == "network":
        return {"kind": "network", "host": action["host"], "port": action["port"]}
    return {"kind": rkind, field: action[field]}


def validate_args(args: Sequence[str]) -> None:
    if len(args) > MAX_PROCESS_ARGS:
        raise CanonicalError("too_many_arguments")
    for a in args:
        raw = _utf8(a)
        if len(raw) > MAX_ARG_BYTES:
            raise CanonicalError("argument_too_long")
        if "\x00" in a:
            raise CanonicalError("argument_contains_nul")


def action_bytes(action: Mapping[str, Any]) -> bytes:
    """op || resource canonical bytes || (write mode | args)."""
    kind = action.get("kind")
    if kind not in _ACTION_SHAPE:
        raise CanonicalError("unknown_kind")
    op = OPERATIONS[_ACTION_SHAPE[kind][0]]
    out = bytes([op]) + resource_bytes(action_resource(action))
    if kind == "file_write":
        mode = action["mode"]
        if mode not in WRITE_MODES:
            raise CanonicalError("invalid_write_mode")
        out += bytes([WRITE_MODES[mode]])
    elif kind == "process_execute":
        args = action["args"]
        validate_args(args)
        out += struct.pack(">Q", len(args))
        for a in args:
            raw = a.encode("utf-8")
            out += struct.pack(">Q", len(raw)) + raw
    return out
