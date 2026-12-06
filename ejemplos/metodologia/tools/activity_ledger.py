"""One line per tool run in this machine's activity ledger (tool events).

Same file and record shape as the pull/push events that s3-sync/_activity_log.sh writes
(`s3-sync/_activity/<MACHINE_NAME>.jsonl`), so `s3-sync/activity.sh --log` lists tool runs next to syncs.

What a record holds: ts, start, machine, role, op ("tool:<name>"), mode ("run"), status ("ok"/"failed"),
exit (the exit code), host. Never the arguments: a ticket key, a page id, a CQL query or a path can name a
client or a person.

mode is "run", never "go": every reader that decides something from the ledger (the push hub guard, the
sync guard's `since`, `activity.sh --stale`) only counts op pull/push with mode go, so a tool run cannot
move an overwrite-guard window.

Writing the ledger must never fail the tool: every error here is swallowed.
"""
from __future__ import annotations

import datetime as _dt
import json
import os
import re
import socket
from pathlib import Path
from typing import Callable

_CHANGES = Path(__file__).resolve().parents[1]
CONFIG = _CHANGES / "s3-sync" / "config.env"
ACTIVITY_DIR = _CHANGES / "s3-sync" / "_activity"


def _now() -> str:
    return _dt.datetime.now(_dt.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def _config_value(cfg: Path, key: str) -> str:
    """KEY="value" from the shell config, the way knowledge_capture.machine() reads MACHINE_NAME.
    The unfilled template placeholder (`<short-name-for-this-machine>`) counts as unset."""
    try:
        for ln in cfg.read_text(encoding="utf-8", errors="replace").splitlines():
            m = re.match(rf'^{key}="?([^"#]+)"?', ln.strip())
            if m and "<" not in m.group(1) and m.group(1).strip():
                return m.group(1).strip()
    except OSError:
        pass
    return ""


def record(tool: str, exit_code: int, start: str, cfg: Path = CONFIG, act_dir: Path = ACTIVITY_DIR) -> bool:
    """Append one event; True when written. A machine with no MACHINE_NAME writes nothing (no stray
    unknown.jsonl in the shared record)."""
    try:
        machine = _config_value(cfg, "MACHINE_NAME")
        if not machine:
            return False
        rec = {
            "ts": _now(),
            "machine": machine,
            "role": _config_value(cfg, "MACHINE_ROLE") or "unknown",
            "op": f"tool:{tool}",
            "mode": "run",
            "status": "ok" if exit_code == 0 else "failed",
            "exit": int(exit_code),
            "host": socket.gethostname(),
            "start": start,
        }
        act_dir.mkdir(parents=True, exist_ok=True)
        with open(act_dir / f"{machine}.jsonl", "a", encoding="utf-8") as fh:
            fh.write(json.dumps(rec) + "\n")
        return True
    except Exception:  # noqa: BLE001 — a broken ledger loses a record, never the tool's result
        return False


def _code(e: SystemExit) -> int:
    c = e.code
    if c is None:
        return 0
    return c if isinstance(c, int) else 1


def run(tool: str, main: Callable[[], int], **kw) -> int:
    """Run a CLI main(), record its exit code, return it. SystemExit (argparse) and an uncaught
    exception are recorded too, then re-raised unchanged."""
    start = _now()
    try:
        rc = main()
    except SystemExit as e:
        record(tool, _code(e), start, **kw)
        raise
    except BaseException:
        record(tool, 1, start, **kw)
        raise
    rc = 0 if rc is None else rc
    record(tool, rc, start, **kw)
    return rc


def run_main(tool: str, main: Callable[[], int]) -> int:
    """For a tool's `if __name__ == "__main__":` block. Only the CLI entry records — a test or another
    tool calling main() directly writes nothing."""
    if os.environ.get("ACTIVITY_LEDGER", "").lower() in ("0", "off", "no"):
        return main()
    return run(tool, main)
