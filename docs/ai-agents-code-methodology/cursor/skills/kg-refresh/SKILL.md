---
name: kg-refresh
description: >-
  Rebuild or refresh the ticket knowledge graph (graphify corpus) after new
  writeups land. Use when closing a ticket loop, after adding STATUS/PLAYBOOK
  lessons or knowledge items, when the `day` skill says a refresh is due, or when
  the user asks to refresh /kg. Publisher machine only for rebuild; contributors
  file a refresh request instead.
version: 2026-12-06.3
---

# kg-refresh — rebuild ticket knowledge graph (publisher only)

Invoke: Cursor `/kg-refresh` or ask for the `kg-refresh` skill by name. The same procedure
exists as a Claude Code skill; where the tools differ, the step says so.

## Step 1 — locate the scripts

Walk up from the current folder (works when the agent was opened in a subfolder):

```bash
KG=""; d="$PWD"
while [ "$d" != "/" ]; do
  if [ -f "$d/data/knowledge-graph/kg_refresh.sh" ]; then KG="$d/data/knowledge-graph"; break; fi
  d="$(dirname "$d")"
done
[ -n "$KG" ] || echo "No knowledge graph in this repo (data/knowledge-graph/kg_refresh.sh not found)."
```

Course copy of the scripts: `docs/knowledge-graph/` (an older cut — subcommands such as
`request`, `queue` and `check-seed` may be missing there; add them in your own repo).
If `KG` is empty, use the fallback at the end and say so.

## Step 1b — role gate (read first)

Only the machine holding the publisher baton rebuilds. `aws s3 sync` is last-writer-wins: a
second machine's rebuild publishes a different `community_labels.json` and silently destroys the
hand-authored names. The push script refuses `knowledge-graph/` from a contributor, but only
after an hour of naming work has been spent.

```bash
S3="$KG/../changes/s3-sync"
grep -E '^- \*\*(Machine|Role)' "$S3/IDENTITY.md" 2>/dev/null
(cd "$S3" && ./publisher.sh status)
```

- **Contributor, or the baton names another machine** → do **not** rebuild. File a request and
  push it, then tell the user it is queued for the publisher:

  ```bash
  bash "$KG/kg_refresh.sh" request "<what changed, and why the graph needs it>"
  (cd "$S3" && ./data-push.sh --go)   # "refresh_queue/ only" on knowledge-graph/ is SUCCESS here
  ```

- **`IDENTITY.md` missing or the baton unreadable** → STOP and say so (re-login first). Do not
  assume publisher.
- **Publisher holding the baton** → read `bash "$KG/kg_refresh.sh" queue`, then continue.

## When to run it (publisher)

- The `day` skill says it is **due**: a fixed weekday (the standing rule is Thursday, at day end)
  or **5 or more** requests in the queue — until a scheduled nightly rebuild replaces the manual one.
- The user asks for it **on the publisher**. Never start one unasked.
- Budget it: about an hour and ~100 naming judgements. Only a third to a half of the
  hand-authored community names survive a rebuild even with stable ids — a refresh is a naming
  cost, not free.

## Procedure (publisher)

1. **Prepare** — `bash "$KG/kg_refresh.sh" prepare` stages the corpus (ticket folders, hub files,
   topic-folder READMEs and main documents, **knowledge items**) in out-of-repo scratch, dodging the
   gitignored-`data/` detect gotcha. Capture the printed scratch path.
2. **Extract** — run graphify's full pipeline on that path, unchanged. Cursor ships no graphify
   skill: follow the project's extraction procedure with Cursor subagents, or hand this one step to
   a Claude Code session on the same publisher machine (it dispatches extraction subagents itself).
   - **Hash seed (mandatory):** `export PYTHONHASHSEED=0` as the first line of every graphify shell
     block, in the same call as the Python — clustering iterates sets of node ids, so without a
     fixed seed the partition changes run to run. Never run those blocks with `python -I`.
   - **Node-id convention (mandatory, append to every extraction prompt):** derive the id from
     what the entity *is*, never from the file or chunk that mentioned it — `ticket_<key>`,
     `sym_<snake_name>`, `cfg_<file_stem>`, `hub__<file_stem>_<slug>`,
     `knowledge__<owner>_<item_stem>`, `rationale_<slug>`, `concept_<slug>`. The same entity gets
     the same id in every chunk and every run. Measured once without it: about one node id in eight
     survived a refresh, and every carried name was lost.
3. **Check the seed** — if your script has it, `bash "$KG/kg_refresh.sh" check-seed`; a mismatch
   means re-cluster with the seed before naming anything.
4. **Finalize** — `bash "$KG/kg_refresh.sh" finalize` (copy artifacts, sync the in-place graph,
   leak-check that nothing escaped `data/`). A missing `graph.json` means step 2 did not complete.
5. **Re-anchor the names** — `kg_labels.py remap --write`; name every `STILL UNNAMED` cluster
   (2–5 words, the subject matter, not a ticket number). **Audit the carried names too**: a match is
   not a fit — measured once, more than half of the carried names no longer described their
   community. Then `kg_labels.py inject-html --write`, and the gate `kg_labels.py check` must report
   0 unnamed and 0 lost.
6. **Clear, publish, smoke-test** — only after `check` passed:

   ```bash
   bash "$KG/kg_refresh.sh" queue --clear     # must also delete the consumed keys in the bucket
   (cd "$S3" && ./data-push.sh --go)          # ALL roots, knowledge-graph/ included
   bash "$KG/kg_query.sh" <known-ticket-id>   # the kg skill
   ```

   `--clear` must remove consumed requests from the bucket, not only archive them locally —
   otherwise the next pull resurrects the queue on every machine. Never a contributor `--delete`.
7. **Report** node / edge / community counts, the path to `output/graph.html`, and (best effort)
   which tickets are new since the previous graph.

## Gotchas

- Some graphify setups respect `.gitignore` and see **0 files** inside gitignored `data/` — that is
  why `prepare` stages outside the repo.
- `refresh_queue/` lives under `knowledge-graph/` but is the contributor mailbox; the push's baton
  gate exempts it.
- Node labels can carry customer names → the graph is internal only; everything stays under the
  gitignored `data/`.

## If graphify is not installed / not publisher

Do not fail the methodology. Ensure instead:

1. `data/changes/STATUS.md` updated.
2. Per-ticket writeup complete; durable lessons written as knowledge items.
3. `SHARP_EDGES.md` / `PLAYBOOK.md` updated if a reusable lesson exists.
4. Contributor: refresh **request** filed + pushed if a rebuild is warranted.

Tell the user the graph rebuild was skipped and the STATUS fallback remains authoritative.
