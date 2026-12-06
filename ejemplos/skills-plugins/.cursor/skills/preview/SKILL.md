---
name: preview
description: >-
  See a processed document the way the user sees it: the real app preview page, locally, with
  before (what a non-prod environment produced) next to after (this checkout, a fix branch, or
  the release a production tenant runs), plus an item-by-item compare. Use when support reports
  a document failing for a tenant, to see a fix the way QA will before merging, to look at a
  reported document without logging in, or to check a branch changes (or does not change) a
  document. Needs local setup (Docker, a dev env file, read-only cloud access).
version: 2026-12-06.3
---

# preview: a document in the real preview page, before and after (local)

Tool: `data/changes/tools/preview/preview.sh` in the project repo (README beside it). It lives in
the shared record, not in git, and arrives without its execute bit: always run it as
`bash ./preview.sh`. Read-only cloud profile via `PREVIEW_PROFILE`. **Not shipped in this course**
— this skill documents the shape and the limits so you can build the equivalent for your stack.

```bash
cd <repo>/data/changes/tools/preview
bash ./preview.sh --doc <id>                                  # dev; after = this checkout
bash ./preview.sh --doc <id> --src <worktree of the fix>       # after = a fix branch
bash ./preview.sh --doc <id> --env stg --before-only           # just look (nothing re-run)
bash ./preview.sh --release <tenant> --file <path/outside/data/doc.docx>   # support case, document on no env
bash ./preview.sh --stop                                       # always: containers, worktrees, run folders
```

- `--doc`: the `evidence` skill resolves an app URL to an id, or take it from `discover`.
- `--release` takes a tenant name or a release tag. The tag comes from the deployment config, which
  records the version the tenant is *meant* to run, not proof of what is live: pull that config
  first and quote the tag and its commit in the report.
- Page on `localhost`; views side by side, `--before-only` (also the fallback if the after fails),
  `--after-only`. Read `compare.txt` in the run folder: first line = verdict.

## Reading the result

1. **Identical** on a branch that should change the output: the change does not reach this
   document's path.
2. The before is what the env ran **then**. If the run manifest says the image changed since the
   run, run once with `--src` on the env's commit first: a difference may be the deploy, not your
   branch.
3. A **single** difference in an LLM-produced field can be variance: run it again before believing it.
4. "Works" with `--release` rules out the tenant's code on that input, not the prod runtime: the
   after runs in the **dev** image. Say so in the report.

## Hard rules (its limits)

1. ⛔ **Customer documents never go inside `data/`** — it is pushed to the shared store. Keep a
   support file outside the repo; the script refuses a `--file` inside `data/`, and `--stop`
   deletes the run folders: always `--stop` after a support case.
2. Do not attach, upload or paste a customer document or its output anywhere (ticket, chat, PR).
   Report counts and what you saw; refer to the tenant by role in anything shared.
3. It spends real LLM calls and runs Docker: one document at a time, `--stop` after.
4. Re-login before drawing any conclusion from a cloud error.
5. It is a **viewing aid, not a gate**: it does not replace the contract repro, the deployed-image
   gate or the tests. It does cover the "look at the output" step in the real page.
6. Prod *code* only, never prod *access*: nothing reads from or writes to production.

## Report back

Per file: tenant + tag (and commit), what was found or the failure, what the page showed (both
panes render?), the `compare.txt` first line, and the dev-runtime caveat (reading 4).
