---
name: day
description: >-
  Start-of-day and end-of-day routine for the shared record. Run `day start` before any
  work (pull the team's latest, then a briefing) and `day end` before stopping (publish
  today's writeups). Also: who synced recently, and moving the KG publisher role for travel.
version: 2026-12-06.3
---

# day — open and close the working day

> **Why this is a skill and not just a doc.** The rule "pull at the start, push at the end"
> sat in an operations doc for months and was not being followed on the publisher machine —
> nothing recorded a sync, so nothing could show the drift. Documentation cannot enforce a
> habit; a callable routine can. Read this for the **shape**, not the commands: every
> dangerous step answers a question first, and where the answer is ambiguous it **stops and
> asks**.

The shared record under `data/` is only as current as the last sync, and nothing else
prompts it. Two moments, packaged:

```
day start     # pull the team's latest, then a short orientation briefing
day end       # publish today's work, and flag the KG if the corpus moved
day status    # who pulled/pushed recently, across machines; who holds the KG baton
day baton     # hand the publisher role to another machine (travel, leave, handover)
```

Everything below runs on **macOS, Linux and WSL** — plain `bash`, no PowerShell.
Course copy of the scripts: `ejemplos/metodologia/s3-sync/` (start from
`config.env.example` — **never** ship a real `config.env`).

## Step 1 — find the sync folder and read this machine's role

The role decides what you are allowed to do. Read it **before** any bucket write.

Walk up from the current folder, so this works when the agent was opened in a subfolder too:

```bash
S3=""; d="$PWD"
while [ "$d" != "/" ]; do
  if [ -f "$d/data/changes/s3-sync/data-pull.sh" ]; then S3="$d/data/changes/s3-sync"; break; fi
  d="$(dirname "$d")"
done
[ -n "$S3" ] || echo "No shared-record sync found: open <your-repo> (or a folder inside it)."
sed -n '1,20p' "$S3/IDENTITY.md"
```

If `S3` is empty, tell the user this repo has no shared record and STOP.

No `IDENTITY.md`, or it looks stale? Regenerate — it is what the agent reads to learn its
role, and a stale card once named an AWS profile that had been deleted:

```bash
(cd "$S3" && ./identity.sh --write)
```

## Step 2 — `day start`

1. **⚠️ Check for unpublished local work FIRST.**
   Since the overwrite guard v2 (2026-11-27) a pull no longer overwrites a file edited here:
   it keeps your copy when the bucket's is older, and stops with exit 6 when both sides
   changed it. The check still matters — unpublished work is invisible to teammates, and a
   file renamed locally is still re-created under its old name.

   ```bash
   (cd "$S3" && ./data-push.sh --root changes)   # dry run — anything listed is local-only work
   ```

   `--root changes` limits the sweep to the only root that moves day to day (measured 212s → 123s:
   a trim, not an order of magnitude). Fine for this check; use the full sweep when publishing.

   ⚠️ **Publisher holding an unpublished graph build** (`knowledge-graph/` rebuilt or its scripts
   edited locally, not yet pushed): `changes` is then NOT the only root that moved. Check both —
   `./data-push.sh --root changes --root knowledge-graph` — and until the graph is published pull
   with `./data-pull.sh --go --root changes`. Measured 2026-11-01: a full pull replaced a held
   rehearsal build and its edited scripts; the pre-pull snapshot (`data/_prepull/<ts>/`) was the
   only way back.

   Nothing listed → go on. Something listed → say what it is and offer to publish it
   first; do **not** pull past it without the user's explicit go-ahead.

2. **Pull.** Never `--delete`. The script now protects you, but you must READ what it says.

   ```bash
   (cd "$S3" && ./data-pull.sh --go)
   ```

   Before applying anything it dry-runs, runs the **overwrite guard** on every file it would
   replace, **snapshots** those files into `data/_prepull/<timestamp>/`, and lists them. It then
   downloads only the files it checked. What to act on:

   - **"keep <file> (edited here; the bucket copy is older)"** — your unpushed edit was kept,
     not reverted. Nothing to do; it goes up at day end.
   - **"⚠️ N existing local file(s) will be REPLACED"** — files you did not edit here, replaced by
     a teammate's newer copy (snapshot kept). Read the list to the user; no merge is needed.
     To undo the whole pull: `cp -a data/_prepull/<ts>/. data/`
   - **"same-size update the sync could not see"** — a teammate's edit that kept the byte size
     (the CLI never downloads those); fetched one by one, snapshot first.
   - ⛔ **Exit 6, "edited BOTH here and in the bucket"** — everything else was pulled; the named
     files were left as yours. Read them out, diff each against the bucket copy, fold theirs
     into yours, then mark it merged when you publish:
     `aws s3 cp "s3://$BUCKET/$PREFIX/<root>/<path>" - --profile "$PROFILE" | diff - <local>` →
     merge → `./data-push.sh --go --mark-merged <root>/<path>`. Never `--allow-clobber` unasked:
     on a pull it takes theirs wholesale (yours goes to the snapshot).
   - ⛔ **Exit 4, "the overwrite guard could not run"** — almost always an expired token:
     re-login (below) and run it again.
   - **Exit code 3, "CASE-COLLIDING FILES"** — two bucket objects differ only in
     capitalisation and map to one file on this machine. **Stop.** The pull would pick a
     winner at random. Delete the wrong-cased key in the bucket first; canonical casing for
     ticket docs is lowercase `<ticket-id>.md` (placeholder pattern).

   Credential error? **Re-login before concluding anything** — an expired cached token
   looks exactly like a permissions problem: `aws sso logout && aws sso login`.

<!-- BEGIN kit-check (agent kit — identical text in the Claude and Cursor day skills) -->
2b. **Is this machine's agent kit current?** The pull brings the canonical skills; it does not
   install them. Compare this skill's `version:` line with the kit's:

   ```bash
   KIT="$(dirname "$S3")/ai-agent-methodology/cursor"      # the Cursor pack in this course
   echo "kit: $(cat "$KIT/VERSION.txt")"
   grep -m1 '^version:' "$(dirname "$(dirname "$(dirname "$S3")")")/.cursor/skills/day/SKILL.md" 2>/dev/null
   ```

   Different (or no `version:` line) → tell the user to re-copy the skills and rules from the
   pack (the bootstrap script leaves existing files unchanged, so this is a deliberate copy:
   `cp -R "$KIT/skills/." .cursor/skills/`, same for `rules/*.mdc`).
   Never install it silently. If the project shares a client-name list, the pull also rebuilt
   `.sanitise-names` from it — quote its
   `client-name list: N name(s)` line in the briefing; a warning there means names are missing.
<!-- END kit-check -->

3. **See who else has been active:** `(cd "$S3" && ./activity.sh)`

3b. **Refresh the ticket status table** (seconds; prints ≤ 5 lines — paste them into the briefing):

   ```bash
   (cd "$(dirname "$S3")/tools" && uv run -q --with openpyxl python ticket_status/sync.py)
   ```

   Optional: only if the project keeps a status table generated from the tracker + Git host.
   Publisher: rewrites the status workbook and the `.md` made from it, from the tracker (status, type, links) and
   the Git host (PR, merge date, first release). Contributor: same summary, **writes nothing** — a binary workbook
   with two writers is last-writer-wins. `skipped — workbook is open` → ask the user to close it and re-run.
   `CANARY FAILED` → nothing was written; read the run log before anything else.

3c. **Service failures in the last 24 h** (≈1 min; counts only, downloads nothing — paste the group lines into the
   briefing):

   ```bash
   T="$(dirname "$S3")/tools/evidence"
   (cd "$T" && uv run -q --with boto3 python evidence.py discover --env dev --since 24h --list; \
               uv run -q --with boto3 python evidence.py discover --env stg --since 24h --list)
   ```

   `--list` exists because the first live run found ~240 problem runs in 24 h on dev: a downloading discover would
   trip its own `--max-runs` guard every morning. Exit 2 → re-login first. Exit 6 → the bucket stopped keeping old versions: tell the user. To collect evidence
   for a group, use the `evidence` skill (`fetch --doc <id>`, or `discover --since 2h` without `--list`).

<!-- BEGIN ticket-groups (agent kit — identical text in the Claude and Cursor day skills) -->
3d. **Ticket groups** (seconds; paste the two result lines into the briefing). Every ticket belongs to a group —
   e.g. product, platform or methodology (your project's list) — taken from its ticket card's `group:`, else `TICKET_GROUPS.tsv`, else
   the repository of its PR. The knowledge graph reads it. Optional: only if the project keeps ticket cards
   (the `ticket_card` tool is not shipped in this course — skip the step without it).

   ```bash
   TC="$(dirname "$S3")/tools/ticket_card/ticket_card.py"; C="$(dirname "$S3")"
   python3 "$TC" validate "$C" --table "$C/TICKET_GROUPS.tsv" | tail -1
   python3 "$TC" missing  "$C" --table "$C/TICKET_GROUPS.tsv" --status "$C/STATUS_Tickets.md"
   ```

   `FAIL` → run `validate` without `tail` and fix the named card or table line. `group missing: N` above 0 → for
   each ticket listed, ask the user its group and write it into the ticket's card (own tickets) or as a row in
   `TICKET_GROUPS.tsv` (`ticket<TAB>group<TAB>basis`).
<!-- END ticket-groups -->

4. **Orient — history first, status second.** Newest `data/changes/_RESUME_*.md` (older days: `_PENDING_*.md`), then
   `data/changes/STATUS.md` for your area, then `git fetch --all --prune` and
   `git status -sb` (and `gh pr list` if PRs are in play — read-only). Use the **kg** skill
   for prior art before designing anything — never a grep of `data/changes/` as the first move.

5. **Publisher machines only** (`IDENTITY.md` says PUBLISHER): check the baton and the
   refresh queue.

   ```bash
   (cd "$S3" && ./publisher.sh status)                     # do we still hold the baton?
   bash "$(dirname "$S3")/../knowledge-graph/kg_refresh.sh" queue   # any refresh requests pending?
   (cd "$S3" && ./delete.sh --check)                       # deleted files that came back (report only)
   ```

   Report what is pending; do **not** start a refresh unasked — it is ~100 naming
   judgements and a full hour, and a half-named graph passes no gate.

<!-- BEGIN kg-due (agent kit — identical text in the Claude and Cursor day skills) -->
5b. **Is a knowledge-graph refresh due?** Publisher only. Standing rule until a scheduled
   nightly refresh replaces it:

   ```bash
   KGQ="$(dirname "$S3")/../knowledge-graph/refresh_queue"
   echo "KG refresh requests: $(ls "$KGQ"/*.request 2>/dev/null | wc -l) · today: $(date +%A)"
   ```

   The refresh is **due** when today is **Thursday** (run it at day end) or the queue holds
   **5 or more** requests (run it today). Due → say "KG refresh due: <Thursday | N requests>"
   in the briefing and propose a slot; the user picks the time, never start it unasked (~1 h,
   ~100 naming judgements). Not due → one line: "KG: N request(s), next refresh Thursday."
<!-- END kg-due -->

6. **Brief the user in a few lines**, then stop. `day start` prepares the machine; it
   does not choose the work.

## Step 3 — `day end`

1. **Write the day down before publishing it**: the ticket doc under
   `data/changes/<ticket>/`, a `STATUS.md` row, any follow-up in `FOLLOWUPS.md`. Work with
   no written record is indistinguishable from work that never happened.

<!-- BEGIN knowledge-step (agent kit — identical text in the Claude and Cursor day skills) -->
1b. **Capture today's durable knowledge.** The rule: agent memory holds only personal,
   in-flight state. Anything someone else would be worse off not knowing — a lesson, a
   constraint, a design decision, a convention — goes into the shared record, once, written by
   you. Design: `data/changes/knowledge-capture/design.md`. Course note: the
   `knowledge_capture.py` helper is not shipped here — without it, take owner/machine from
   `IDENTITY.md`, write the items by hand in the format below, and run the `sanitise-diff`
   skill over them instead of the two gates in e.

   ```bash
   KC="$(dirname "$S3")/tools/knowledge_capture/knowledge_capture.py"
   OWNER="$(python3 "$KC" owner)"; MACH="$(python3 "$KC" machine)"   # MACH = file-name-safe machine name
   K="$(dirname "$S3")/knowledge/$OWNER"; mkdir -p "$K"
   ```

   a. Ask the user: *"What did today produce that someone else would be worse off not
      knowing?"* Draft candidate items from the day's work — ticket docs touched, decisions
      taken in the conversation, a gate or tool that misled you. The user confirms, edits or
      drops each one. **Zero items is a valid answer**; say so in the closing summary.
   b. **Memory sweep.** List what you wrote to your own agent memory today (Claude Code:
      `~/.claude/projects/*/memory/`; Cursor: rules or plans you created). Anything durable is
      promoted as an item, and the memory entry is **trimmed** to a one-line pointer
      `→ changes/knowledge/<owner>/<file>`. Memory keeps only in-flight state.
   c. Write each item as `$K/<YYYY-MM-DD>-<slug>.md` in the item format
      (`data/changes/knowledge/README.md`). **Only ever edit files in your own owner folder.**
      Every item carries `domain:`, a list — `[product]` (how the system, its inputs, the
      platform or the environments behave), `[methodology]` (how we work: agents, the shared
      record, gates, process), or `[product, methodology]` only when a reader of EACH would be
      worse off without it. Propose it per item; the user confirms it with the item. `validate`
      rejects an item without it.
   d. **Client names.** Ask: *"Did today's work meet a client name that is not in the list?"*
      New names go one per line into `$(dirname "$S3")/sanitise-names.d/<YYYY-MM-DD>-$MACH.txt`
      — append if today's file already exists (or add a `-b` suffix); never edit a file whose
      name carries another machine. The push only sends files carrying this machine's name.
   e. **Gates — both must pass before the preview push:**

      ```bash
      python3 "$KC" validate "$K"
      python3 "$KC" names-check "$K" --names "$(dirname "$S3")/sanitise-names.d"
      ```

      `BLOCKED` → rewrite the item by role ("a representative input document"), never by name.
      `ABORT` (name list missing) → do not publish items; pull first.
<!-- END knowledge-step -->

2. **Preview, and read the file list.** This is the sanitisation moment — no keys, no
   secrets, nothing that should not enter the shared record.

   ```bash
   (cd "$S3" && ./data-push.sh)
   ```

   The preview of `changes/` alone takes **~7 minutes** (it lists every object) — not a hang;
   wait for it.

   ⚠️ Watch for **fixture files** (`.docx`/`.pdf` under fixture / issue / sample dirs, or a
   customer-named folder directly under `data/`). An extractor run re-saves fixtures in place, and
   a re-saved fixture can keep its exact byte size while its hash changes. Do not push over the
   bucket's pristine copy — restore yours from the bucket instead.

3. **Publish.** Never `--delete`.

   ```bash
   (cd "$S3" && ./data-push.sh --go)
   ```

   A contributor push that reports it **skipped `knowledge-graph/`** is correct, not an
   error — only `refresh_queue/` goes up from a contributor machine.

   The overwrite guard v2 (2026-11-27) checks **every** file, not only the hub files:
   - **"stale … skipped"** — a teammate changed it since this machine last pulled and we did not
     touch it: our copy is old, so it is not uploaded. Correct; pull tomorrow morning as usual.
   - ⛔ **Exit 4 — "REFUSED"** — a file we edited was ALSO changed in the bucket since our last
     pull. `aws s3 sync` has no merge, so pushing would replace theirs. **Read the named files out
     to the user, diff each against the bucket copy, merge, then push with `--mark-merged`:**

   ```bash
   (cd "$S3" && source ./config.env && \
     aws s3 cp "s3://$BUCKET/$PREFIX/changes/STATUS.md" - --profile "$PROFILE" | diff - ../STATUS.md)
   # after merging theirs into ours:
   (cd "$S3" && ./data-push.sh --go --mark-merged changes/STATUS.md)
   ```

   Do NOT pass `--allow-clobber` on your own initiative — it uploads the refused files over
   theirs and is for "the user has confirmed ours supersedes theirs", nothing less. Exit 4 with
   "the overwrite guard could not run" is an expired token: re-login and retry.

   Measured 2026-09-18: a push four minutes after a colleague closed his day destroyed his entire
   `STATUS.md` section AND his activity ledger — and nothing on this machine looked wrong
   afterwards, so it went a full day unnoticed. The guard does not fire when our copy is
   byte-identical to the bucket's, so a file we just pulled is never a collision.


<!-- BEGIN kg-request (agent kit — identical text in the Claude and Cursor day skills) -->
4. **Flag the graph if its inputs moved.** The graph reads ticket folders, the hub files, the
   main documents of topic folders **and knowledge items**. If today added or materially changed
   any of them — a knowledge item written in step 1b counts — file one request and push it:

   ```bash
   bash "$(dirname "$S3")/../knowledge-graph/kg_refresh.sh" request "<what changed, and why it matters>"
   (cd "$S3" && ./data-push.sh --go)
   ```

   One file per request, so two people never overwrite each other. Contributors never refresh.

4b. **Publisher only — is the refresh due today?** Thursday, or 5+ requests in the queue
   (count as in `day start` step 5b). Due → ask the user: *"Run the KG refresh now (~1 h)?"*
   Yes → the `kg-refresh` skill; after its checks pass, `kg_refresh.sh queue --clear`, then push
   **all roots** (`knowledge-graph/` included). No → write "KG refresh overdue: <reason>" into
   the resume file so tomorrow's `day start` raises it again.
<!-- END kg-request -->

5. **Confirm it landed:** `(cd "$S3" && ./activity.sh)` — this machine's push should read
   minutes old.

## `day status`

```bash
(cd "$S3" && ./activity.sh)          # last pull/push per machine
(cd "$S3" && ./activity.sh --log)    # full event stream
(cd "$S3" && ./publisher.sh status)  # who may rebuild and publish the KG
```

⚠️ It reports what was **recorded**. A machine that has never run the instrumented scripts
shows nothing; absence of a record is not evidence of no activity.

## `day baton` — moving the publisher role

One machine publishes the knowledge graph, because `aws s3 sync` is last-writer-wins with
no merge: two publishers silently destroy each other's hand-authored community names. The
baton is an advisory lock kept **in the bucket**, so either machine can check it.

```bash
(cd "$S3" && ./publisher.sh status)
(cd "$S3" && ./publisher.sh release)            # outgoing machine, FIRST
(cd "$S3" && ./publisher.sh claim "why")        # incoming machine, SECOND
```

The receiving machine must also set `MACHINE_ROLE="publisher"` in `config.env` and re-run
`./identity.sh --write`, or its agent keeps reading CONTRIBUTOR and declines the work it
now owns. `claim --force` overrides a held baton — confirm with the user every time.

## Rules that hold in every branch

- **Never `--delete`.** Publisher-only, deliberate, and only right after a fresh pull.
- **Deleting from the shared store** is `./delete.sh` (publisher), never `aws s3 rm` or `--delete` —
  otherwise the other machines upload it again on their next push (it leaves a tombstone they honour).
- **Never push `knowledge-graph/` from a contributor.** The tool enforces it; do not work
  around it.
- **Re-login before diagnosing an access error** — the error describes your cached token.
- **The human owns outward actions.** This skill syncs the shared record; it does not push
  branches, open PRs, deploy, or message anyone.
