---
name: kg
description: >-
  History-first ticket knowledge-graph lookup — the CodeGraph analog for tickets and
  lessons. Deterministic neighbours (explain), shortest path between two tickets (path)
  and node-name discovery (find). Use at session start, BEFORE designing a fix near a
  known area, or to answer "what relates to X" / "how are A and B connected" — before
  grepping data/changes/. Falls back to STATUS when there is no graph.
version: 2026-12-06.3
---

# kg — ticket knowledge graph query

Fast, deterministic lookup over the ticket/lessons graph (built by `kg-refresh`, lives under
the gitignored `data/knowledge-graph/`). No LLM — it reads `output/graph.json` directly.

## When to use (proactively)

- Stage **1 Orient** of the methodology, and whenever the user names a ticket id, a symptom
  area or a component, or asks "have we seen this before?".
- **Before designing a fix near a known area** — surface the related tickets and the
  danger-zone cluster you must not regress.
- **"What relates to X?"** → neighbours. **"How are A and B connected?"** → shortest path.
  **Exact node name unknown** → `find`.

## Step 1 — locate the script

```bash
KG=""; d="$PWD"
while [ "$d" != "/" ]; do
  if [ -f "$d/data/knowledge-graph/kg_query.sh" ]; then KG="$d/data/knowledge-graph"; break; fi
  d="$(dirname "$d")"
done
[ -n "$KG" ] || echo "No knowledge graph in this repo (data/knowledge-graph/kg_query.sh not found)."
```

Course copy: `docs/knowledge-graph/kg_query.sh`. If `KG` is empty, use the **Fallback** and say so.

## Step 2 — run the query

```bash
bash "$KG/kg_query.sh" <ticket-or-topic>     # neighbours (explain)
bash "$KG/kg_query.sh" <A> <B>               # shortest path
bash "$KG/kg_query.sh" find <substring>      # discover node names
```

On Windows, run the same script through WSL/bash if that is how the project runs it.

- Tokens are fuzzy-matched. Wrong node → `find` for the exact id, then re-query.
- Needs a **Python 3.10+** that can `import graphify` (the script tries a pinned interpreter
  first). On a bare machine: `bash "$KG/kg_refresh.sh" bootstrap`, or a venv by hand — never a
  bare system `pip install` (PEP 668 refuses it). `find` works with plain `python3`.
- Graph missing or stale → pull first (`day start`). Still stale → file a refresh request
  (`kg-refresh` skill, contributor path). Only the **publisher** rebuilds.

## Step 3 — use the result

1. Read **only** the ticket docs and `SHARP_EDGES.md` entries the query points to. The graph
   tells you *what to read*; it does not replace reading them.
2. Status-first: `git branch -a`, `gh pr list` (read-only), skim `data/changes/STATUS.md`.
3. Summarise in the output format below — **do not start coding**.

## Fallback (no graph, or the script fails)

1. Search `data/changes/STATUS.md` for the topic / symptom terms.
2. Open the newest matching `data/changes/<id>/<id>.md`.
3. Skim `data/changes/SHARP_EDGES.md`.
4. Use `git log --oneline -- <paths>` for file-overlap history.

State clearly that you used the fallback.

## Output format

```text
KG / history-first
- Query: …
- Related tickets: …
- Danger zones / sharp edges: …
- Live status (branch/PRs): …
- What to read next: …
- Recommendation: (base / constraints / whether to proceed to triage)
```

## Notes

- Freshness: the graph is only as current as the last refresh — a ticket filed this week may not
  be a node yet; say so if a lookup for a recent ticket comes up empty.
- The graph reads ticket folders, hub files, topic-folder READMEs and **knowledge items** (each
  with a `domain`); agent memory is not a source.
- Confidentiality: node labels can carry customer names → internal only; everything stays under
  the gitignored `data/`.
