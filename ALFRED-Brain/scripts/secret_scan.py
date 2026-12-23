#!/usr/bin/env python3
"""Scan a checkout (and optionally its git history) for secrets before they go public.

Usage:
    python3 scripts/secret_scan.py                # scan the current checkout
    python3 scripts/secret_scan.py --history      # also scan every added line in all commits
    python3 scripts/secret_scan.py --root PATH    # scan another folder

Exit code 0 means nothing was found, 1 means at least one finding, 2 means a usage error.
A finding never prints the whole value: only its first six characters are shown.
Clearly fake placeholder values (such as the ones in tests) are ignored.
"""
from __future__ import annotations

import argparse
import os
import re
import subprocess
import sys
from dataclasses import dataclass
from pathlib import Path

DEFAULT_ROOT = Path(__file__).resolve().parents[2]

SKIP_DIRS = {
    ".git",
    "node_modules",
    "DerivedData",
    "build",
    ".build",
    "models",
    "__pycache__",
    ".venv",
    "venv",
    ".pytest_cache",
    ".ruff_cache",
    "htmlcov",
    "dist",
}
SKIP_SUFFIXES = {
    ".png", ".jpg", ".jpeg", ".gif", ".webp", ".pdf", ".zip", ".gz", ".ipa",
    ".gguf", ".db", ".sqlite", ".sqlite3", ".bin", ".o", ".a", ".so", ".dylib",
    ".heic", ".mov", ".mp4", ".ttf", ".woff", ".woff2",
}
MAX_BYTES = 2_000_000

# A value containing one of these words is a documented placeholder or a test fixture.
PLACEHOLDER_MARKERS = (
    "example",
    "placeholder",
    "dummy",
    "fake",
    "changeme",
    "replace",
    "your_",
    "your-",
    "insert_",
    "xxxx",
    "1234567890",
    "abcdefghij",
    "<your",
)
REPEATED_RUN = re.compile(r"(.)\1{15,}")


@dataclass(frozen=True)
class Rule:
    kind: str
    pattern: re.Pattern[str]


@dataclass(frozen=True)
class Finding:
    where: str
    line: int
    kind: str
    masked: str


RULES = (
    Rule("google_api_key", re.compile(r"AIza[0-9A-Za-z_\-]{35}")),
    Rule("groq_api_key", re.compile(r"gsk_[A-Za-z0-9]{20,}")),
    Rule("anthropic_api_key", re.compile(r"sk-ant-[A-Za-z0-9_\-]{20,}")),
    Rule("openai_api_key", re.compile(r"sk-(?!ant-)(?:proj-)?[A-Za-z0-9_\-]{20,}")),
    Rule(
        "github_token",
        re.compile(r"(?:ghp|gho|ghu|ghs|ghr)_[A-Za-z0-9]{30,}|github_pat_[A-Za-z0-9_]{30,}"),
    ),
    Rule("aws_access_key", re.compile(r"(?:AKIA|ASIA)[0-9A-Z]{16}")),
    Rule("stripe_key", re.compile(r"sk_live_[A-Za-z0-9]{20,}")),
    Rule("slack_token", re.compile(r"xox[baprs]-[A-Za-z0-9\-]{10,}")),
    Rule("private_key_block", re.compile(r"-----BEGIN (?:[A-Z ]+ )?PRIVATE KEY-----")),
    Rule("jwt", re.compile(r"eyJhbGciOi[A-Za-z0-9_\-]{20,}")),
)


def is_placeholder(value: str) -> bool:
    """True for obviously fake values: documented examples, fixtures and repeated characters."""
    low = value.lower()
    if any(marker in low for marker in PLACEHOLDER_MARKERS):
        return True
    return REPEATED_RUN.search(value) is not None


def mask(value: str) -> str:
    """Show enough to find the value, never enough to use it."""
    return f"{value[:6]}… [{len(value)} chars]"


def secrets_in(text: str) -> list[tuple[str, str]]:
    """Return (kind, value) for each live-looking secret in one line of text."""
    found: list[tuple[str, str]] = []
    for rule in RULES:
        for match in rule.pattern.finditer(text):
            value = match.group(0)
            if not is_placeholder(value):
                found.append((rule.kind, value))
    return found


def sensitive_name(name: str) -> str | None:
    """Return a finding kind when a file must never be committed, whatever its content."""
    low = name.lower()
    if low == ".env" or (low.startswith(".env.") and low != ".env.example"):
        return "env_file"
    if low in {"id_rsa", "id_ed25519", "id_ecdsa", "id_dsa"}:
        return "ssh_private_key"
    if low.endswith((".p8", ".p12", ".pfx", ".mobileprovision", ".provisionprofile", ".keystore", ".jks")):
        return "signing_or_key_store_file"
    if name == "Secrets.xcconfig" or low == "googleservice-info.plist" or low.startswith("gha-creds-"):
        return "credentials_file"
    return None


def scan_path(root: Path) -> list[Finding]:
    """Scan every text file under root for secret values and unsafe file names."""
    findings: list[Finding] = []
    for folder, dirs, files in os.walk(root):
        dirs[:] = sorted(d for d in dirs if d not in SKIP_DIRS and not (Path(folder) / d).is_symlink())
        for name in sorted(files):
            path = Path(folder) / name
            if path.is_symlink():
                continue
            rel = path.relative_to(root).as_posix()
            kind = sensitive_name(name)
            if kind is not None:
                findings.append(Finding(rel, 0, kind, "(file name)"))
            if path.suffix.lower() in SKIP_SUFFIXES:
                continue
            try:
                if path.stat().st_size > MAX_BYTES:
                    continue
                data = path.read_bytes()
            except OSError:
                continue
            if b"\x00" in data[:4096]:
                continue
            text = data.decode("utf-8", errors="replace")
            for number, line in enumerate(text.splitlines(), start=1):
                for found_kind, value in secrets_in(line):
                    findings.append(Finding(rel, number, found_kind, mask(value)))
    return findings


def scan_history(root: Path) -> list[Finding]:
    """Scan every added line in every commit reachable from any ref (deleted secrets stay in history)."""
    proc = subprocess.run(
        ["git", "-C", str(root), "log", "--all", "-p", "-U0", "--no-merges", "--no-color", "--format=commit %H"],
        capture_output=True,
        text=True,
        errors="replace",
    )
    if proc.returncode != 0:
        raise RuntimeError(f"git log failed: {proc.stderr.strip()[:200]}")
    findings: list[Finding] = []
    seen: set[tuple[str, str, str, str]] = set()
    commit = ""
    path: str | None = None
    for line in proc.stdout.splitlines():
        if line.startswith("commit "):
            commit, path = line[7:].strip(), None
            continue
        if line.startswith("diff --git "):
            path = None
            continue
        if line.startswith("+++ b/"):
            path = line[6:]
            continue
        if not commit or path is None or not line.startswith("+") or line.startswith("+++"):
            continue
        for kind, value in secrets_in(line[1:]):
            masked = mask(value)
            key = (commit[:12], path, kind, masked)
            if key not in seen:
                seen.add(key)
                findings.append(Finding(f"commit {commit[:12]}:{path}", 0, kind, masked))
    return findings


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="Scan a checkout for secrets. Never prints full values.")
    parser.add_argument("--root", type=Path, default=DEFAULT_ROOT, help="folder to scan (default: repository root)")
    parser.add_argument("--history", action="store_true", help="also scan every added line in all git commits")
    args = parser.parse_args(argv)
    root = args.root.resolve()
    if not root.is_dir():
        print(f"Not a folder: {root}", file=sys.stderr)
        return 2
    findings = scan_path(root)
    if args.history:
        try:
            findings += scan_history(root)
        except RuntimeError as exc:
            print(f"History scan failed: {exc}", file=sys.stderr)
            return 2
    for finding in findings:
        place = f"{finding.where}:{finding.line}" if finding.line else finding.where
        print(f"{place}: {finding.kind} {finding.masked}")
    if findings:
        print(f"{len(findings)} finding(s). Do not push until each one is a known placeholder or removed.")
        return 1
    print("No secrets found.")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
