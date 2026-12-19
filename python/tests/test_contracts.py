"""Strict contract behaviour: no extra fields, no coercion, canonical
validation at construction, frozen results."""

import pytest
from pydantic import ValidationError

from ultron_harness import (
    ExecuteRequest,
    ExecutionResult,
    IssueRequest,
    KernelConfig,
    canonical,
    parse_action,
)

READ = {"kind": "file_read", "path": "/w/a.txt"}


def test_extra_fields_are_rejected():
    with pytest.raises(ValidationError):
        ExecuteRequest.model_validate({"subject": "jarvis", "tool": "files.read", "action": READ, "token": "t", "x": 1})
    with pytest.raises(ValidationError):
        parse_action({**READ, "follow_symlinks": True})


def test_types_are_not_coerced():
    for port in ["443", 443.0, True]:
        with pytest.raises(ValidationError):
            parse_action({"kind": "network_connect", "host": "a.io", "port": port})
    parse_action({"kind": "network_connect", "host": "a.io", "port": 443})


def test_canonical_validation_runs_at_construction():
    for bad in [
        {"kind": "file_read", "path": "relative"},
        {"kind": "file_read", "path": "/a\nb"},
        {"kind": "network_connect", "host": "API.example.com", "port": 443},
        {"kind": "network_connect", "host": "127.1", "port": 80},
        {"kind": "network_connect", "host": "a.io", "port": 0},
        {"kind": "process_execute", "executable": "/bin/ls", "args": ["a\x00b"]},
        {"kind": "file_write", "path": "/w/a", "mode": "truncate"},
        {"kind": "teleport", "path": "/w/a"},
    ]:
        with pytest.raises(ValidationError):
            parse_action(bad)


def test_identifiers_are_strict():
    for ident in ["Jarvis", "", "-x", "a" * 129, "files read"]:
        with pytest.raises(ValidationError):
            ExecuteRequest(subject=ident, tool="files.read", action=parse_action(READ), token="t")


def test_issue_window_must_be_positive():
    with pytest.raises(ValidationError):
        IssueRequest(subject="jarvis", tool="t", action=parse_action(READ), ceiling="T0", not_before=10, expires_at=10)
    with pytest.raises(ValidationError):
        IssueRequest(subject="jarvis", tool="t", action=parse_action(READ), ceiling="T4", not_before=1, expires_at=2)


def test_kernel_config_validation():
    good = "ab" * 32
    KernelConfig(workspace_roots=["/w"], trusted_owner_keys=[good])
    for kwargs in [
        dict(workspace_roots=["w"], trusted_owner_keys=[good]),
        dict(workspace_roots=["/w"], trusted_owner_keys=["AB" * 32]),
        dict(workspace_roots=["/w"], trusted_owner_keys=[]),
        dict(workspace_roots=[], trusted_owner_keys=[good]),
    ]:
        with pytest.raises(ValidationError):
            KernelConfig(**kwargs)


def test_results_are_frozen_reports():
    r = ExecutionResult(status="denied", reason="token_expired")
    with pytest.raises(ValidationError):
        r.status = "permitted"
    assert not r.permitted


def test_action_bytes_layout():
    raw = canonical.action_bytes({"kind": "file_write", "path": "/a", "mode": "append"})
    assert raw == bytes([2]) + bytes.fromhex("0100000000000000022f61") + bytes([3])
    raw = canonical.action_bytes({"kind": "process_execute", "executable": "/a", "args": ["x"]})
    assert raw == bytes([5]) + bytes.fromhex("0300000000000000022f61") + (1).to_bytes(8, "big") + (1).to_bytes(8, "big") + b"x"
