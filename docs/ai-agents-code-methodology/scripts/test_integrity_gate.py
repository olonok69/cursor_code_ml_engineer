#!/usr/bin/env python3
"""Test-integrity gate: flag test changes that weaken a test after it went RED.

Compares test files between a base ref (the RED commit) and the working tree
(or, with --staged, the index) and reports:

  removed-assert   an assert / self.assert* / pytest.raises line removed with no
                   replacement assert in the same hunk
  changed-literal  an assert line replaced by one with different literal values
  added-skip       pytest.mark.skip / skipif / xfail, pytest.skip( / pytest.xfail(,
                   unittest.skip* added
  deleted-test     a `def test_*` present at base and gone from the new version

A weakening the human has approved is listed in `.test-integrity-allow` at the
repo root (`path::test_name  reason`, or `path  reason` for a whole file) or
passed as `--allow path::test_name:reason`. Approved findings print as
"approved: <reason>" and do not fail the gate.

Exit codes: 0 clean (or all approved), 1 unapproved findings, 2 usage or git
error. The gate fails closed: it never exits 0 when it could not run.

Known limits: line-based, not an AST. A rewritten assert with the same
literals is treated as a refactor and not flagged. New untracked files are
not inspected (adding a file cannot weaken an existing test).

Usage:
  test_integrity_gate.py [--base REF] [--staged] [--glob PATTERN ...]
                         [--allow path::test:reason ...] [--allow-file FILE]
"""

from __future__ import annotations

import argparse
import re
import subprocess
import sys
from dataclasses import dataclass
from pathlib import Path

DEFAULT_GLOBS = ("tests/**/*.py", "**/test_*.py", "**/*_test.py")
ALLOW_FILE = ".test-integrity-allow"

ASSERT_RE = re.compile(r"^\s*assert\b|\bself\.assert\w*\(|\bpytest\.raises\(")
SKIP_RE = re.compile(
    r"\bpytest\.mark\.(?:skip|skipif|xfail)\b|\bpytest\.(?:skip|xfail)\(|\bunittest\.skip\w*"
)
TEST_DEF_RE = re.compile(r"^\s*(?:async\s+)?def\s+(test_\w+)\s*\(")
ANY_DEF_RE = re.compile(r"^\s*(?:async\s+)?def\s+(\w+)\s*\(")
LITERAL_RE = re.compile(
    r"""[rbuRBU]{0,2}'(?:\\.|[^'\\])*'|[rbuRBU]{0,2}"(?:\\.|[^"\\])*"|\b\d+(?:\.\d+)?(?:e[+-]?\d+)?\b|\b(?:True|False|None)\b"""
)
HUNK_RE = re.compile(r"^@@ -(\d+)(?:,\d+)? \+(\d+)(?:,\d+)? @@")


class GitError(Exception):
    pass


@dataclass
class Finding:
    kind: str
    path: str
    line: int
    test: str | None
    old: str = ""
    new: str = ""
    approved: str | None = None


def git(*args: str, cwd: Path) -> str:
    proc = subprocess.run(["git", *args], cwd=cwd, capture_output=True, text=True)
    if proc.returncode != 0:
        raise GitError(f"git {' '.join(args)}: {proc.stderr.strip() or proc.returncode}")
    return proc.stdout


def enclosing_def(lines: list[str], lineno: int) -> str | None:
    """Name of the nearest `def` at or above 1-based `lineno`."""
    for text in reversed(lines[: max(lineno, 0)]):
        m = ANY_DEF_RE.match(text)
        if m:
            return m.group(1)
    return None


def literals(text: str) -> list[str]:
    return LITERAL_RE.findall(text)


def parse_diff(diff: str):
    """Yield (path, old_path, [(old_no, text)], [(new_no, text)]) per hunk."""
    path = old_path = None
    removed: list[tuple[int, str]] = []
    added: list[tuple[int, str]] = []
    old_no = new_no = 0
    in_hunk = False

    def flush():
        if in_hunk and (removed or added):
            yield (path or old_path, old_path or path, list(removed), list(added))

    for raw in diff.splitlines():
        if raw.startswith("diff --git "):
            yield from flush()
            path = old_path = None
            removed, added, in_hunk = [], [], False
        elif raw.startswith("--- ") and not in_hunk:
            old_path = None if raw[4:] == "/dev/null" else raw[6:]
        elif raw.startswith("+++ ") and not in_hunk:
            path = None if raw[4:] == "/dev/null" else raw[6:]
        elif raw.startswith("@@"):
            yield from flush()
            removed, added = [], []
            m = HUNK_RE.match(raw)
            if not m:
                raise GitError(f"unparseable hunk header: {raw}")
            old_no, new_no = int(m.group(1)), int(m.group(2))
            in_hunk = True
        elif in_hunk and raw.startswith("-"):
            removed.append((old_no, raw[1:]))
            old_no += 1
        elif in_hunk and raw.startswith("+"):
            added.append((new_no, raw[1:]))
            new_no += 1
        elif in_hunk and raw.startswith(" "):
            old_no += 1
            new_no += 1
    yield from flush()


def scan(repo: Path, base: str, staged: bool, globs: list[str]) -> list[Finding]:
    pathspecs = [f":(glob){g}" for g in globs]
    diff_args = ["diff", "--no-color", "--no-ext-diff", "-U0", "--no-renames",
                 "--src-prefix=a/", "--dst-prefix=b/"]
    if staged:
        diff_args.append("--cached")
    diff = git(*diff_args, base, "--", *pathspecs, cwd=repo)

    def old_lines(p: str) -> list[str]:
        return git("show", f"{base}:{p}", cwd=repo).splitlines()

    def new_lines(p: str) -> list[str]:
        if staged:
            try:
                return git("show", f":{p}", cwd=repo).splitlines()
            except GitError:
                return []
        f = repo / p
        return f.read_text(encoding="utf-8").splitlines() if f.exists() else []

    findings: list[Finding] = []
    cache: dict[tuple[str, str], list[str]] = {}

    def lines_for(side: str, p: str) -> list[str]:
        key = (side, p)
        if key not in cache:
            cache[key] = old_lines(p) if side == "old" else new_lines(p)
        return cache[key]

    removed_tests: dict[str, list[tuple[int, str, str]]] = {}
    for path, old_path, removed, added in parse_diff(diff):
        added_asserts = [(n, t) for n, t in added if ASSERT_RE.search(t)]
        added_texts = {t.strip() for _, t in added}
        for n, text in removed:
            m = TEST_DEF_RE.match(text)
            if m:
                removed_tests.setdefault(old_path, []).append((n, m.group(1), text))
            if not ASSERT_RE.search(text) or text.strip() in added_texts:
                continue
            test = enclosing_def(lines_for("old", old_path), n)
            if added_asserts:
                new_n, new_text = added_asserts.pop(0)
                if literals(new_text) != literals(text):
                    findings.append(Finding("changed-literal", path or old_path, new_n,
                                            test, text.strip(), new_text.strip()))
            else:
                findings.append(Finding("removed-assert", old_path, n, test, text.strip()))
        for n, text in added:
            if SKIP_RE.search(text):
                test = enclosing_def(lines_for("new", path), n) if path else None
                if text.lstrip().startswith("@"):  # decorator: name the def below it
                    below = (ANY_DEF_RE.match(t) for t in lines_for("new", path)[n:])
                    nxt = next((m for m in below if m), None)
                    test = nxt.group(1) if nxt else test
                findings.append(Finding("added-skip", path, n, test, new=text.strip()))

    for old_path, entries in removed_tests.items():
        current = "\n".join(lines_for("new", old_path))
        for n, name, text in entries:
            if not re.search(rf"^\s*(?:async\s+)?def\s+{name}\s*\(", current, re.M):
                findings.append(Finding("deleted-test", old_path, n, name, text.strip()))
    return findings


def parse_allow(entries: list[str], allow_file: Path) -> dict[tuple[str, str | None], str]:
    allowed: dict[tuple[str, str | None], str] = {}
    for entry in entries:
        if "::" in entry:
            p, rest = entry.split("::", 1)
            name, sep, reason = rest.partition(":")
        else:
            p, sep, reason = entry.partition(":")
            name = None
        if not sep or not reason.strip():
            raise ValueError(f"--allow needs path[::test]:reason, got {entry!r}")
        allowed[(p, name or None)] = reason.strip()
    if allow_file.exists():
        for raw in allow_file.read_text(encoding="utf-8").splitlines():
            line = raw.strip()
            if not line or line.startswith("#"):
                continue
            parts = line.split(None, 1)
            if len(parts) < 2:
                raise ValueError(f"{allow_file.name}: entry needs a reason: {line!r}")
            key, reason = parts
            p, _, name = key.partition("::")
            allowed[(p, name or None)] = reason.strip()
    return allowed


def main(argv: list[str] | None = None) -> int:
    ap = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    ap.add_argument("--base", help="RED commit (default: merge-base HEAD origin/development)")
    ap.add_argument("--staged", action="store_true", help="compare the index, not the working tree")
    ap.add_argument("--glob", action="append", help="test file glob (repeatable)")
    ap.add_argument("--allow", action="append", default=[], metavar="PATH[::TEST]:REASON")
    ap.add_argument("--allow-file", help=f"allow-list file (default: <repo>/{ALLOW_FILE})")
    ap.add_argument("--repo", default=".", help="repository path (default: cwd)")
    try:
        args = ap.parse_args(argv)
    except SystemExit as exc:
        return 0 if exc.code == 0 else 2

    try:
        repo = Path(git("rev-parse", "--show-toplevel", cwd=Path(args.repo)).strip())
        base = args.base or git("merge-base", "HEAD", "origin/development", cwd=repo).strip()
        git("rev-parse", "--verify", "--quiet", f"{base}^{{commit}}", cwd=repo)
        allow_file = Path(args.allow_file) if args.allow_file else repo / ALLOW_FILE
        allowed = parse_allow(args.allow, allow_file)
        findings = scan(repo, base, args.staged, args.glob or list(DEFAULT_GLOBS))
    except (GitError, ValueError, OSError) as exc:
        print(f"test-integrity-gate: ERROR: {exc}", file=sys.stderr)
        return 2

    failing = 0
    for f in findings:
        f.approved = allowed.get((f.path, f.test)) or allowed.get((f.path, None))
        status = f"approved: {f.approved}" if f.approved else "FAIL"
        print(f"{f.path}:{f.line}: {f.kind} [{f.test or '?'}] {status}")
        if f.old:
            print(f"    - {f.old}")
        if f.new:
            print(f"    + {f.new}")
        failing += 0 if f.approved else 1

    if failing:
        print(f"test-integrity-gate: {failing} unapproved weakening(s) since {base[:12]}. "
              f"Restore the test, or have the human approve it in {ALLOW_FILE}.")
        return 1
    print(f"test-integrity-gate: clean since {base[:12]} ({len(findings)} approved).")
    return 0


if __name__ == "__main__":
    sys.exit(main())
