---
name: knowledge-capture
description: >-
  One-off capture of the durable knowledge this machine holds locally (agent memory, Cursor
  rules and plans, unpublished files, unpushed commits) into the shared record as one file per
  item under data/changes/knowledge/<owner>/. Run once per machine, after day start, when
  asked to "capture my knowledge" or on first adoption of the shared knowledge record.
version: 2026-12-06.3
---

# knowledge-capture — move what this machine knows into the shared record

Item format: `data/changes/knowledge/README.md` (front matter: title, type, `domain`, `status`,
`origin_source`). After this one-off run, `day end` does the same thing daily for that day's work.

**The rule.** Agent memory holds only personal, in-flight working state. Anything durable — a
lesson, a constraint, a design decision, a convention — is written once into the shared record.
Test: would a different person, on a different machine, with a different agent, be worse off not
knowing it? Yes → item. Only matters to my current task → stays local.

## Step 0 — inventory (dry run first)

List, with counts per kind, what this machine holds: Cursor project rules and plans
(`.cursor/rules/`, `.cursor/plans/` or wherever your version keeps them), personal skills, any
other agent's memory folder, local-only `data/` files (`data-push.sh` dry run) and unpushed
commits (`git log @{u}..`). Read the counts aloud. If a kind you know you have reads 0, STOP and
report it — that is a bug in the inventory, not an empty machine. Keep the inventory (paths +
hashes, never contents) in a `_capture/` folder that is **never synced**.

## Step 1 — ask what the files cannot show

Cursor keeps **User Rules** (Settings → Rules) in the account, not on disk. Ask the user to paste
them if they have any; treat the paste as one more source.

## Step 2 — classify every source

| disposition | when |
|---|---|
| `personal` | in-flight state, preferences, this machine's setup |
| `already-shared` | the fact is already in a common file (ticket doc, STATUS, PLAYBOOK, SHARP_EDGES, CONVENTIONS) — check by searching, do not assume |
| `promote` | durable, and not in any common file |
| `publish-needed` | not knowledge but unpublished work — list it to the user at the end |

Classify by **content**, not by file name. One source can yield several items.

## Step 3 — write the items

One file per item: `data/changes/knowledge/<owner>/<YYYY-MM-DD>-<slug>.md`, `status: raw`, and
`domain:` as a list — `[product]` (how the system, its inputs, the platform, the environments
behave), `[methodology]` (how we work: agents, the shared record, gates, process), or both only
when a reader of EACH would be worse off without it. Plain words: what, why, where it was earned,
how to apply. **No customer names** — refer to documents by role. Only ever create or edit files
in your own owner folder. New customer names you meet go to the user as proposals for the shared
name list, never into items.

## Step 4 — gates, then review with the user

Every item has a domain and front matter; counts reconcile (every source has a disposition);
the `sanitise-diff` name scan is clean over the new items. Then show the items grouped by type,
one line each (title + domain + source). The user approves, edits or drops each.

## Step 5 — trim, record, publish

Trim each promoted source to a one-line pointer `→ changes/knowledge/<owner>/<file>` (back it up
first). Append one line per run to `data/changes/knowledge/<owner>/CAPTURES-<machine>.md`, then
publish with `day end` — its preview must list the items and **no** `_capture/` path.
