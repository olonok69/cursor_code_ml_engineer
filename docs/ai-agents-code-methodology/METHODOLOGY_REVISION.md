# Methodology revision

| | |
|---|---|
| **Revision** | `2026-12-06.3` |
| **Date** | 2026-12-06 |
| **Previous revision in this volume** | 2026-11-01 ("knowledge items carry a domain") |
| **Kit stamp** | [`cursor/VERSION.txt`](cursor/VERSION.txt) and the `version:` line of every skill under [`cursor/skills/`](cursor/skills/) |

This volume is the **Cursor edition** of the methodology. The canonical source is the internal
shared record of the team that runs it day to day; this folder is a genericised port of it
(no customer, person, account or ticket specifics), with Cursor's own paths and mechanisms.

## What changed since 2026-11-01

- **The author does not move its own goalposts** (new guardrail, [`README.md`](README.md)). Once a
  test is confirmed RED its assertions are frozen; removing an assert, loosening an expected value
  or adding skip/xfail in the GREEN step needs the human's explicit, recorded approval.
- **Test-integrity gate** — [`scripts/test_integrity_gate.py`](scripts/test_integrity_gate.py)
  (stdlib only) with its tests and [`USAGE`](scripts/test_integrity_gate_USAGE.md): diffs test files
  against the RED commit, fails closed, approvals only via a reasoned allow-list line. It was
  canaried on a gutted test file before being trusted.
- **Inputs chosen at the edges** — "Generic solutions only" now says: for a pure helper over input
  shapes, a property test whose generators include the boundary values; plant the bug, see it go
  red, then trust the green ([`TECHNICAL.md`](TECHNICAL.md) §4, new subsection).
- **New guardrails** in the README table: *Validate the instrument* now says canary the
  **negative** ("nothing found" must be proven capable of changing); *Make an overwrite reversible
  before you make it*; *A name is not an identity across system boundaries*.
- **New README section, "The failure that looks like success"** — instruments that report success
  while doing nothing; every check that gates a decision is itself checked against a case that
  would fail it.
- **Step 11 Persist** — durable lessons, constraints, decisions and conventions are written as
  **knowledge items** in the shared record (one file each, with a `domain`), never left in one
  person's agent memory.
- **Shared-record sync: overwrite guard v2** ([`../../ejemplos/metodologia/s3-sync/`](../../ejemplos/metodologia/s3-sync/)) —
  every file, both directions: a pull keeps a local edit and exits 6 on a both-sides edit; a push
  skips stale files, refuses (exit 4) a both-sides edit, and takes `--mark-merged` after a manual
  merge. `delete.sh` tombstones (exact keys only, `--find` / `--from`); the activity ledger also
  records **tool events** (which machine runs `atl`, `evidence`, … and with what exit code).
- **Skills refreshed to the kit revision** — `day` (kit check, ticket groups, knowledge step,
  KG-due and KG-request blocks), `kg`, `kg-refresh` (role gate, hash seed, node-id convention,
  name audit), `sanitise-diff` (common name list), `methodology-plan` (frozen RED sha); **new**:
  `preview` (needs local setup; a viewing aid, not a gate) and `knowledge-capture` (one-off);
  `atlassian` and `evidence` keep their limits (read-only; writes stay with a person; `discover
  --list` downloads nothing). New always-applied rule `no-agent-attribution.mdc`.
- **Read-only issue tracker / wiki access** — each person's own token; creating, editing,
  commenting or transitioning tickets and updating wiki pages stay with a person.

## Where to look next

- Decks were rebuilt for this revision on 2026-12-10 (still 36 slides): slides 14, 21, 22, 23 and 30 carry
  the frozen RED gate, knowledge items, guard v2 and tombstones; the speaker guides narrate them.
- Cursor surface map and install: [`CURSOR_ADAPTATION.md`](CURSOR_ADAPTATION.md), [`cursor/README.md`](cursor/README.md).
