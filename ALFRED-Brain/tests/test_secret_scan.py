"""Tests for the stdlib secret scanner in ALFRED-Brain/scripts/secret_scan.py."""
from __future__ import annotations

import shutil
import subprocess
import sys
from pathlib import Path

import pytest

SCRIPTS = Path(__file__).resolve().parents[1] / "scripts"
if str(SCRIPTS) not in sys.path:
    sys.path.insert(0, str(SCRIPTS))

import secret_scan  # noqa: E402

REPO_ROOT = Path(__file__).resolve().parents[2]

# Fake values are built by joining two strings so this test file itself never holds a key-shaped literal.
FAKE = {
    "google_api_key": "AIza" + "SyB9k3Lm2Qp7Rt4Vx8Wz1Yc6Nd5Hf0Jg2Ke",
    "groq_api_key": "gsk_" + "Ab3Cd6Ef9Gh2Ij5Kl8Mn1Op4",
    "anthropic_api_key": "sk-ant-" + "api03Kq7Zm2Xr9Tv4Wp8Yn3Lc6Bd5Fh1Jg",
    "openai_api_key": "sk-proj-" + "Zx9Yw8Vu7Ts6Rq5Po4Nm3Lk2",
    "github_token": "ghp_" + "aB3dE5fG7hI9jK1lM3nO5pQ7rS9tU1vW3xY5",
    "aws_access_key": "AKIA" + "Z7Q4W8E2R6T1Y9U3",
    "stripe_key": "sk_live_" + "4eC39HqLyjWDarjtT1zdp7dc",
    "slack_token": "xoxb-" + "9483726150-ZxQwErTyUiOpAsDfGhJkLzXc",
    "private_key_block": "-----BEGIN " + "RSA PRIVATE KEY-----",
    "jwt": "eyJhbGciOi" + "JIUzI1NiIsInR5cCI6IkpXVCJ9.eyJzdWIiOiJ0ZXN0In0.Zx9Yw8Vu7Ts6Rq5Po4Nm",
}


def test_flags_every_key_kind_and_masks_the_value(tmp_path: Path) -> None:
    for kind, value in FAKE.items():
        (tmp_path / f"leak-{kind}.txt").write_text(f"token = {value}\n", encoding="utf-8")
    findings = secret_scan.scan_path(tmp_path)
    assert {f.kind for f in findings} == set(FAKE)
    for finding in findings:
        assert "…" in finding.masked
        for value in FAKE.values():
            assert value not in finding.masked
        assert finding.masked.startswith(FAKE[finding.kind][:6])
        assert finding.line == 1


def test_placeholders_are_ignored(tmp_path: Path) -> None:
    placeholders = [
        "AIza" + "SyExampleKeyThatLooksLongEnough12345",
        "sk-ant-" + "abcdefghijklmnopqrstuv",
        "sk-proj-" + "abcdefghijklmnopqrstuvwx",
        "AIza" + "SyA1234567890abcdefghij",
        "gsk_" + "your_key_goes_here_12345",
        "sk_live_" + "x" * 24,
        "AKIA" + "A" * 16,
    ]
    body = "\n".join(f"KEY={value}" for value in placeholders)
    (tmp_path / "fixtures.txt").write_text(body + "\n", encoding="utf-8")
    assert secret_scan.scan_path(tmp_path) == []


def test_sensitive_file_names_are_flagged(tmp_path: Path) -> None:
    for name in [".env", "AuthKey.p8", "Secrets.xcconfig", "GoogleService-Info.plist", "gha-creds-abc.json", "profile.mobileprovision"]:
        (tmp_path / name).write_text("harmless text\n", encoding="utf-8")
    (tmp_path / ".env.example").write_text("GEMINI_ENABLED=false\n", encoding="utf-8")
    (tmp_path / "README.md").write_text("nothing to see\n", encoding="utf-8")
    findings = secret_scan.scan_path(tmp_path)
    flagged = {f.where for f in findings}
    assert flagged == {".env", "AuthKey.p8", "Secrets.xcconfig", "GoogleService-Info.plist", "gha-creds-abc.json", "profile.mobileprovision"}
    assert ".env.example" not in flagged
    assert all(f.kind != "env_file" or f.where == ".env" for f in findings)


def test_binary_and_large_files_are_skipped(tmp_path: Path) -> None:
    key = FAKE["google_api_key"].encode()
    (tmp_path / "picture.png").write_bytes(b"\x89PNG\r\n\x1a\n" + key)
    (tmp_path / "blob.dat").write_bytes(b"\x00\x01" + key)
    (tmp_path / "huge.txt").write_bytes(b"x" * (secret_scan.MAX_BYTES + 10) + key)
    assert secret_scan.scan_path(tmp_path) == []


def test_cli_exit_codes_and_masking(tmp_path: Path, capsys: pytest.CaptureFixture[str]) -> None:
    clean = tmp_path / "clean"
    clean.mkdir()
    assert secret_scan.main(["--root", str(clean)]) == 0
    assert "No secrets found." in capsys.readouterr().out

    dirty = tmp_path / "dirty"
    dirty.mkdir()
    value = FAKE["anthropic_api_key"]
    (dirty / "notes.txt").write_text(f"line one\nkey: {value}\n", encoding="utf-8")
    assert secret_scan.main(["--root", str(dirty)]) == 1
    out = capsys.readouterr().out
    assert "notes.txt:2: anthropic_api_key" in out
    assert value not in out
    assert "1 finding(s)" in out


def test_history_finds_a_secret_that_was_later_deleted(tmp_path: Path) -> None:
    if shutil.which("git") is None:
        pytest.skip("git is not installed")
    repo = tmp_path / "repo"
    repo.mkdir()
    git = ["git", "-C", str(repo), "-c", "user.name=Test", "-c", "user.email=test@example.invalid"]
    subprocess.run(["git", "-C", str(repo), "init", "-q", "-b", "main"], check=True)
    value = FAKE["openai_api_key"]
    (repo / "notes.txt").write_text(f"key={value}\n", encoding="utf-8")
    subprocess.run([*git, "add", "notes.txt"], check=True)
    subprocess.run([*git, "commit", "-q", "-m", "add notes"], check=True)
    first = subprocess.run([*git, "rev-parse", "--short=12", "HEAD"], capture_output=True, text=True, check=True).stdout.strip()
    subprocess.run([*git, "rm", "-q", "notes.txt"], check=True)
    subprocess.run([*git, "commit", "-q", "-m", "remove notes"], check=True)

    assert secret_scan.scan_path(repo) == []
    history = secret_scan.scan_history(repo)
    assert len(history) == 1
    finding = history[0]
    assert finding.where == f"commit {first}:notes.txt"
    assert finding.kind == "openai_api_key"
    assert value not in finding.masked


def test_repo_checkout_has_no_live_secrets() -> None:
    """Guards the real checkout: only documented placeholders and test fixtures may match."""
    findings = secret_scan.scan_path(REPO_ROOT)
    assert findings == [], [f"{f.where}:{f.line}: {f.kind}" for f in findings[:20]]
