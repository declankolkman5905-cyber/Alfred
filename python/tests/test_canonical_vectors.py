"""Python canonical encoding against the fixed cross-language vectors
(generated independently by scripts/gen_canonical_vectors.sh)."""

import hashlib

import pytest
from pydantic import ValidationError

from ultron_harness import canonical, parse_resource


def test_valid_vectors_match_bytes_and_hash(vectors):
    assert len(vectors["valid"]) >= 16
    for case in vectors["valid"]:
        raw = canonical.resource_bytes(case["resource"])
        assert raw.hex() == case["canonical_hex"], case["name"]
        assert hashlib.sha256(raw).hexdigest() == case["sha256_hex"], case["name"]
        model = parse_resource(case["resource"])
        assert canonical.resource_bytes(model.model_dump()) == raw


def test_invalid_vectors_fail_with_the_rust_code(vectors):
    for case in vectors["invalid"]:
        with pytest.raises(canonical.CanonicalError) as err:
            canonical.resource_bytes(case["resource"])
        assert err.value.code == case["error"], case["name"]
        with pytest.raises(ValidationError):
            parse_resource(case["resource"])


def test_schema_invalid_json_never_parses(vectors):
    for case in vectors["schema_invalid"]:
        with pytest.raises(ValidationError):
            parse_resource(case["json"])


def test_nfc_and_nfd_are_different_identities():
    nfc = canonical.resource_bytes({"kind": "file", "path": "/caf\u00e9"})
    nfd = canonical.resource_bytes({"kind": "file", "path": "/cafe\u0301"})
    assert nfc != nfd


def test_lone_surrogates_are_rejected():
    with pytest.raises(canonical.CanonicalError) as err:
        canonical.resource_bytes({"kind": "file", "path": "/\ud800"})
    assert err.value.code == "invalid_utf8"
