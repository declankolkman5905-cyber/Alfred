"""Cross-language parity with the Rust kernel and the fail-closed executor.

Tokens are built and signed here with the `cryptography` package from the
documented layout, then verified by Rust (and the reverse), so the token
encoding is pinned by two independent implementations."""

import base64
import hashlib
import json
import os
import struct

import pytest
from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PrivateKey, Ed25519PublicKey

from ultron_harness import (
    ExecuteRequest,
    IssueRequest,
    Kernel,
    KernelConfig,
    NativeKernelUnavailable,
    canonical,
    canonical_resource_native,
    chess_solve,
    issue_token,
    parse_action,
)
from ultron_harness.native import load_library

TOKEN_DOMAIN = b"ULTRON-4.1/KEYSTONE/CAPABILITY-TOKEN/v1\x00"
KEY_ID_DOMAIN = b"ULTRON-4.1/KEYSTONE/KEY-ID/v1\x00"
OPS = {"file_read": 1, "file_write": 2, "file_delete": 3, "network_connect": 4, "process_execute": 5}


def b64url(raw: bytes) -> str:
    return base64.urlsafe_b64encode(raw).rstrip(b"=").decode()


def python_token(seed, subject, tool, action, ceiling, nbf, exp, token_id=None) -> str:
    sk = Ed25519PrivateKey.from_private_bytes(seed)
    pk = sk.public_key().public_bytes_raw()
    body = bytes([1]) + (token_id or os.urandom(16)) + hashlib.sha256(KEY_ID_DOMAIN + pk).digest()
    for s in (subject, tool):
        body += struct.pack(">Q", len(s)) + s.encode()
    body += bytes([OPS[action["kind"]]]) + canonical.resource_hash(canonical.action_resource(action))
    body += bytes([ceiling]) + struct.pack(">QQ", nbf, exp)
    return b64url(body + sk.sign(TOKEN_DOMAIN + body))


def config(owner_pk: bytes, root="/w", **kw) -> KernelConfig:
    return KernelConfig(workspace_roots=[root], trusted_owner_keys=[owner_pk.hex()], **kw)


def request(tool, action, token, subject="jarvis") -> ExecuteRequest:
    return ExecuteRequest(subject=subject, tool=tool, action=parse_action(action), token=token)


READ = {"kind": "file_read", "path": "/w/notes.txt"}


def test_native_canonical_encoding_matches_python(native, vectors):
    for case in vectors["valid"]:
        code, raw = canonical_resource_native(json.dumps(case["resource"]).encode())
        assert code == 0 and raw.hex() == case["canonical_hex"], case["name"]
    for case in vectors["invalid"]:
        code, msg = canonical_resource_native(json.dumps(case["resource"]).encode())
        assert code == 3 and msg.decode() == case["error"], case["name"]


def test_python_signed_tokens_are_accepted_by_rust(native, owner, now):
    seed, pk = owner
    calls = []
    with Kernel(config(pk)) as k:
        k.register_tool("notes.read", lambda inv, data: calls.append(inv) or b"note")
        tok = python_token(seed, "jarvis", "notes.read", READ, 0, now - 5, now + 60)
        r = k.execute(request("notes.read", READ, tok))
        assert (r.status, r.output) == ("permitted", b"note")
        assert calls[0]["action"] == READ and calls[0]["tier"] == "T0"
        # Tamper with one signed byte (the ceiling): signature check fails.
        raw = bytearray(base64.urlsafe_b64decode(tok + "=" * (-len(tok) % 4)))
        tok2 = python_token(seed, "jarvis", "notes.read", READ, 0, now - 5, now + 60)
        raw2 = bytearray(base64.urlsafe_b64decode(tok2 + "=" * (-len(tok2) % 4)))
        raw2[len(raw2) - 64 - 17] ^= 0x03
        r = k.execute(request("notes.read", READ, b64url(bytes(raw2))))
        assert (r.status, r.reason) == ("denied", "token_invalid_signature")
        assert len(calls) == 1 and raw  # the original was used exactly once


def test_rust_issued_tokens_verify_in_python(native, owner, now):
    seed, pk = owner
    req = IssueRequest(subject="jarvis", tool="notes.read", action=parse_action(READ), ceiling="T1",
                       not_before=now, expires_at=now + 60)
    tok = issue_token(seed, req)
    raw = base64.urlsafe_b64decode(tok + "=" * (-len(tok) % 4))
    body, sig = raw[:-64], raw[-64:]
    Ed25519PublicKey.from_public_bytes(pk).verify(sig, TOKEN_DOMAIN + body)
    assert body[0] == 1
    assert body[17:49] == hashlib.sha256(KEY_ID_DOMAIN + pk).digest()
    off = 49
    for expected in (b"jarvis", b"notes.read"):
        (n,) = struct.unpack(">Q", body[off:off + 8])
        assert body[off + 8:off + 8 + n] == expected
        off += 8 + n
    assert body[off] == 1  # read
    assert body[off + 1:off + 33] == canonical.resource_hash({"kind": "file", "path": "/w/notes.txt"})
    assert body[off + 33] == 1  # T1
    assert struct.unpack(">QQ", body[off + 34:off + 50]) == (now, now + 60)
    assert len(body) == off + 50


def test_tools_run_only_on_a_permit(native, owner, now):
    seed, pk = owner
    calls = []
    with Kernel(config(pk)) as k:
        k.register_tool("notes.read", lambda inv, data: calls.append(1) or b"ok")
        tok = python_token(seed, "jarvis", "notes.read", READ, 0, now - 5, now + 60)
        assert k.execute(request("notes.read", READ, tok)).permitted
        assert k.execute(request("notes.read", READ, tok)).reason == "token_already_used"
        # Python cannot fabricate a decision: there is no decision input at all.
        assert k.execute_raw(b'{"decision":"permit"}').reason == "malformed_request"
        assert k.execute(request("notes.read", READ, "permit")).reason == "token_malformed"
        other = {"kind": "file_read", "path": "/w/other.txt"}
        tok = python_token(seed, "jarvis", "notes.read", READ, 0, now - 5, now + 60)
        assert k.execute(request("notes.read", other, tok)).reason == "resource_mismatch"
        tok = python_token(seed, "jarvis", "notes.read", READ, 0, now - 5, now + 60)
        assert k.execute(request("notes.read", READ, tok, subject="intruder")).reason == "subject_mismatch"
        tok = python_token(seed, "jarvis", "notes.read", READ, 0, now - 5, now + 60)
        assert k.execute(request("messages.send", READ, tok)).reason == "unknown_tool"
        tok = python_token(seed, "jarvis", "notes.read", READ, 0, now - 120, now - 60)
        assert k.execute(request("notes.read", READ, tok)).reason == "token_expired"
        stranger = os.urandom(32)
        tok = python_token(stranger, "jarvis", "notes.read", READ, 0, now - 5, now + 60)
        assert k.execute(request("notes.read", READ, tok)).reason == "token_unknown_key"
    assert calls == [1]


def test_python_tool_failures_are_never_success(native, owner, now):
    seed, pk = owner

    def boom(inv, data):
        raise RuntimeError("camera unavailable")

    with Kernel(config(pk)) as k:
        k.register_tool("cam.snap", boom)
        k.register_tool("bad.type", lambda inv, data: "not bytes")
        r = k.execute(request("cam.snap", READ, python_token(seed, "jarvis", "cam.snap", READ, 0, now - 5, now + 60)))
        assert r.status == "tool_failed" and "camera unavailable" in r.reason
        r = k.execute(request("bad.type", READ, python_token(seed, "jarvis", "bad.type", READ, 0, now - 5, now + 60)))
        assert r.status == "tool_failed" and "TypeError" in r.reason
        with pytest.raises(ValueError):
            k.register_tool("cam.snap", boom)


def test_builtin_file_tools_and_revocation(native, owner, now, tmp_path):
    seed, pk = owner
    ws = str(tmp_path.resolve())
    write = {"kind": "file_write", "path": ws + "/memo.txt", "mode": "create_new"}
    read = {"kind": "file_read", "path": ws + "/memo.txt"}
    with Kernel(config(pk, root=ws, builtin_file_tools=True)) as k:
        r = k.execute(request("files.write", write, python_token(seed, "jarvis", "files.write", write, 1, now - 5, now + 60)), b"hi")
        assert r.permitted
        tok = python_token(seed, "jarvis", "files.read", read, 0, now - 5, now + 60)
        k.revoke(tok)
        assert k.execute(request("files.read", read, tok)).reason == "token_revoked"
        tok = python_token(seed, "jarvis", "files.read", read, 0, now - 5, now + 60)
        assert k.execute(request("files.read", read, tok)).output == b"hi"
        assert k.classify(parse_action(read))["tier"] == "T0"
    with pytest.raises(RuntimeError):
        k.execute(request("files.read", read, tok))


def test_missing_native_library_fails_closed(tmp_path, monkeypatch):
    with pytest.raises(NativeKernelUnavailable):
        load_library(str(tmp_path / "missing.dylib"))
    monkeypatch.setenv("ULTRON_KERNEL_LIB", str(tmp_path / "missing.dylib"))
    with pytest.raises(NativeKernelUnavailable):
        Kernel(KernelConfig(workspace_roots=["/w"], trusted_owner_keys=["ab" * 32]))
    junk = tmp_path / "libjunk.dylib"
    junk.write_bytes(b"not a library")
    with pytest.raises(NativeKernelUnavailable):
        load_library(str(junk))


def test_chess_solver(native):
    r = chess_solve("8/8/8/8/8/8/1k6/3K3R w - - 0 1", max_moves=5)
    assert (r["outcome"], r["moves"], r["method"]) == ("mate", 5, "full_width")
    assert r["line_san"][-1].endswith("#")
    r = chess_solve("k7/8/2K5/8/8/8/8/7R w - - 0 1", max_moves=3)
    assert r["moves"] == 2 and r["line_san"][0] in ("Kb6", "Kc7")
    with pytest.raises(ValueError):
        chess_solve("not a position")
