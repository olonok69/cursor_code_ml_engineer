import json
from pathlib import Path

import pytest

import activity_ledger as L


def _cfg(tmp_path: Path, name: str = "testbox") -> Path:
    c = tmp_path / "config.env"
    c.write_text(f'MACHINE_NAME="{name}"\nMACHINE_ROLE="contributor"\n')
    return c


def _lines(d: Path, name: str = "testbox") -> list[dict]:
    return [json.loads(l) for l in (d / f"{name}.jsonl").read_text().splitlines()]


def test_record_shape_has_no_arguments(tmp_path: Path) -> None:
    act = tmp_path / "_activity"
    assert L.run("atl", lambda: 0, cfg=_cfg(tmp_path), act_dir=act) == 0
    (r,) = _lines(act)
    assert set(r) == {"ts", "start", "machine", "role", "op", "mode", "status", "exit", "host"}
    assert (r["machine"], r["role"], r["op"], r["mode"], r["status"], r["exit"]) == \
        ("testbox", "contributor", "tool:atl", "run", "ok", 0)


def test_nonzero_and_systemexit_and_crash_are_recorded(tmp_path: Path) -> None:
    act, cfg = tmp_path / "_activity", _cfg(tmp_path)
    assert L.run("atl", lambda: 4, cfg=cfg, act_dir=act) == 4

    def argparse_exit() -> int:
        raise SystemExit(2)
    with pytest.raises(SystemExit):
        L.run("atl", argparse_exit, cfg=cfg, act_dir=act)

    def boom() -> int:
        raise RuntimeError("x")
    with pytest.raises(RuntimeError):
        L.run("atl", boom, cfg=cfg, act_dir=act)
    assert [(r["status"], r["exit"]) for r in _lines(act)] == [("failed", 4), ("failed", 2), ("failed", 1)]


def test_mode_is_never_go_so_sync_guards_ignore_tool_runs(tmp_path: Path) -> None:
    act = tmp_path / "_activity"
    L.run("status-sync", lambda: 0, cfg=_cfg(tmp_path), act_dir=act)
    assert _lines(act)[0]["mode"] != "go"


def test_unwritable_ledger_never_fails_the_tool(tmp_path: Path) -> None:
    blocker = tmp_path / "_activity"
    blocker.write_text("a file where the directory should be")
    assert L.run("atl", lambda: 0, cfg=_cfg(tmp_path), act_dir=blocker) == 0


def test_placeholder_or_missing_machine_writes_nothing(tmp_path: Path) -> None:
    act = tmp_path / "_activity"
    assert L.record("atl", 0, "t", cfg=_cfg(tmp_path, "<short-name-for-this-machine>"), act_dir=act) is False
    assert L.record("atl", 0, "t", cfg=tmp_path / "missing.env", act_dir=act) is False
    assert not act.exists()


def test_cli_entry_records_but_direct_main_call_does_not(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> None:
    """atl.py's __main__ block goes through run_main; importing atl and calling main() (tests, sync.py) does not."""
    calls = []
    monkeypatch.setattr(L, "record", lambda *a, **k: calls.append(a) or True)
    from atlassian import atl
    monkeypatch.setattr(atl, "load_env", lambda: (_ for _ in ()).throw(atl.CredentialsError("none")))
    assert atl.main(["jira", "issue", "X-1"]) == 2
    assert calls == []
    assert L.run_main("atl", lambda: 0) == 0 and len(calls) == 1


def test_switch_off_by_env(monkeypatch: pytest.MonkeyPatch) -> None:
    calls = []
    monkeypatch.setattr(L, "record", lambda *a, **k: calls.append(a) or True)
    monkeypatch.setenv("ACTIVITY_LEDGER", "off")
    assert L.run_main("atl", lambda: 0) == 0 and calls == []
