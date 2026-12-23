import json
import os
import time
from pathlib import Path

import pytest

REPO = Path(__file__).resolve().parents[2]


@pytest.fixture(scope="session")
def vectors():
    return json.loads((REPO / "testvectors" / "canonical_resources.json").read_text(encoding="utf-8"))


@pytest.fixture(scope="session")
def native():
    """The Rust kernel library. Missing => FAIL (a skipped security test is
    a silent hole), unless ULTRON_ALLOW_MISSING_NATIVE=1 is set explicitly."""
    from ultron_harness.native import NativeKernelUnavailable, load_library

    try:
        return load_library()
    except NativeKernelUnavailable as e:
        if os.environ.get("ULTRON_ALLOW_MISSING_NATIVE") == "1":
            pytest.skip(str(e))
        pytest.fail(str(e) + " (set ULTRON_ALLOW_MISSING_NATIVE=1 to skip native tests explicitly)")


@pytest.fixture()
def owner(native):
    from ultron_harness import generate_seed, public_key

    seed = generate_seed()
    return seed, public_key(seed)


@pytest.fixture()
def now():
    return int(time.time())
