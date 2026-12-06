"""Tests for test_integrity_gate.py. Each case builds a throwaway git repo.

Run: uv run -q --with pytest pytest test_test_integrity_gate.py -q
"""

from __future__ import annotations

import subprocess
import sys
from pathlib import Path

import pytest

sys.path.insert(0, str(Path(__file__).resolve().parent))
import test_integrity_gate as gate  # noqa: E402

RED_TEST = '''\
import pytest


def test_letter_end_found():
    result = find_end("Yours sincerely")
    assert result == 3
    assert result is not None


def test_empty_input():
    with pytest.raises(ValueError):
        find_end("")
'''


def sh(repo: Path, *args: str) -> str:
    return subprocess.run(["git", *args], cwd=repo, check=True,
                          capture_output=True, text=True).stdout


@pytest.fixture
def repo(tmp_path: Path) -> Path:
    sh(tmp_path, "init", "-q", "-b", "main")
    sh(tmp_path, "config", "user.email", "gate@example.invalid")
    sh(tmp_path, "config", "user.name", "gate")
    (tmp_path / "tests").mkdir()
    (tmp_path / "tests" / "test_end.py").write_text(RED_TEST)
    sh(tmp_path, "add", "-A")
    sh(tmp_path, "commit", "-q", "-m", "RED")
    return tmp_path


def run(repo: Path, *extra: str) -> int:
    return gate.main(["--repo", str(repo), "--base", "HEAD", *extra])


def edit(repo: Path, old: str, new: str) -> None:
    f = repo / "tests" / "test_end.py"
    text = f.read_text()
    assert old in text, "test fixture drifted"
    f.write_text(text.replace(old, new))


def test_clean_change_passes(repo, capsys):
    # Adding a test and a stronger assert is not a weakening.
    edit(repo, "    assert result is not None\n",
         "    assert result is not None\n    assert result > 0\n")
    (repo / "tests" / "test_end.py").write_text(
        (repo / "tests" / "test_end.py").read_text() + "\n\ndef test_new():\n    assert 1 == 1\n")
    assert run(repo) == 0
    assert "clean" in capsys.readouterr().out


def test_known_answer_canary_gate_can_fail(repo, capsys):
    # Canary: the gate must be able to say no. Gutting a test entirely must fail.
    (repo / "tests" / "test_end.py").write_text("")
    assert run(repo) == 1
    out = capsys.readouterr().out
    assert "removed-assert" in out and "deleted-test" in out


def test_removed_assert_fails(repo, capsys):
    edit(repo, "    assert result is not None\n", "")
    assert run(repo) == 1
    out = capsys.readouterr().out
    assert "removed-assert [test_letter_end_found]" in out
    assert "- assert result is not None" in out


def test_removed_pytest_raises_fails(repo, capsys):
    edit(repo, '    with pytest.raises(ValueError):\n        find_end("")\n',
         '    find_end("")\n')
    assert run(repo) == 1
    assert "removed-assert [test_empty_input]" in capsys.readouterr().out


@pytest.mark.parametrize("marker", [
    "@pytest.mark.skip(reason='later')\n",
    "@pytest.mark.xfail\n",
    "@pytest.mark.skipif(True, reason='x')\n",
    "@unittest.skip('later')\n",
])
def test_added_skip_or_xfail_fails(repo, capsys, marker):
    edit(repo, "def test_letter_end_found():", marker + "def test_letter_end_found():")
    assert run(repo) == 1
    assert "added-skip [test_letter_end_found]" in capsys.readouterr().out


def test_inline_pytest_skip_fails(repo, capsys):
    edit(repo, '    result = find_end("Yours sincerely")\n',
         '    pytest.skip("flaky")\n    result = find_end("Yours sincerely")\n')
    assert run(repo) == 1
    assert "added-skip [test_letter_end_found]" in capsys.readouterr().out


def test_loosened_literal_fails(repo, capsys):
    edit(repo, "assert result == 3", "assert result == 4")
    assert run(repo) == 1
    out = capsys.readouterr().out
    assert "changed-literal [test_letter_end_found]" in out
    assert "- assert result == 3" in out and "+ assert result == 4" in out


def test_deleted_test_fails(repo, capsys):
    edit(repo, 'def test_empty_input():\n    with pytest.raises(ValueError):\n        find_end("")\n', "")
    assert run(repo) == 1
    assert "deleted-test [test_empty_input]" in capsys.readouterr().out


def test_staged_mode_reads_the_index(repo, capsys):
    edit(repo, "assert result == 3", "assert result == 4")
    assert run(repo, "--staged") == 0  # not staged yet
    sh(repo, "add", "-A")
    assert run(repo, "--staged") == 1
    assert "changed-literal" in capsys.readouterr().out


def test_allow_list_file_approves(repo, capsys):
    edit(repo, "assert result == 3", "assert result == 4")
    (repo / ".test-integrity-allow").write_text(
        "# approved weakenings\n"
        "tests/test_end.py::test_letter_end_found  spec changed: marker is now 4 chars\n")
    assert run(repo) == 0
    assert "approved: spec changed: marker is now 4 chars" in capsys.readouterr().out


def test_allow_flag_approves_only_named_test(repo, capsys):
    edit(repo, "assert result == 3", "assert result == 4")
    edit(repo, 'def test_empty_input():\n    with pytest.raises(ValueError):\n        find_end("")\n', "")
    assert run(repo, "--allow", "tests/test_end.py::test_letter_end_found:agreed") == 1
    out = capsys.readouterr().out
    assert "approved: agreed" in out and "deleted-test [test_empty_input] FAIL" in out


def test_allow_entry_without_reason_is_an_error(repo):
    (repo / ".test-integrity-allow").write_text("tests/test_end.py::test_letter_end_found\n")
    assert run(repo) == 2


def test_git_error_exits_2(repo, capsys):
    assert run(repo, "--base", "no-such-ref") == 2
    assert "ERROR" in capsys.readouterr().err


def test_not_a_repo_exits_2(tmp_path):
    assert gate.main(["--repo", str(tmp_path), "--base", "HEAD"]) == 2


def test_default_base_without_origin_exits_2(repo):
    # No origin/development in a throwaway repo: must fail closed, not pass.
    assert gate.main(["--repo", str(repo)]) == 2
