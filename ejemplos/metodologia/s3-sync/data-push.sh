#!/usr/bin/env bash
# Push local data/ -> S3 (only changed files, scoped to docs + KG).
#
# Usage:
#   ./data-push.sh            # dry-run preview (safe; shows what WOULD upload)
#   ./data-push.sh --go       # actually upload
#   ./data-push.sh --go --delete   # also remove S3 objects deleted locally
#   ./data-push.sh --mark-merged changes/<ticket>/x.md   # after merging a refused file by hand (guard v2)
#
# --delete makes S3 mirror local exactly; omit it to only add/update (safer
# when teammates may have pushed files you don't have locally).
set -euo pipefail
cd "$(dirname "$0")"
# When this run STARTED (guard v2). Logged as `start` in the ledger: the next run's guards treat bucket writes
# after this instant as unseen, including those made by another machine while this run was still going.
SYNC_START="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
source ./config.env
# Never synced, whatever the local config.env says (added 2026-10-31, knowledge capture).
# config.env is per machine and NOT synced, so a filter kept only there would leave every
# machine that missed the edit publishing these. Keeping it in the synced script closes that.
#   */_capture/*  — a person's local capture inventory/report: names memory files, plans, branches.
#   s3-sync/.guard-seen/*  — this machine's overwrite-guard base records (guard v2): per machine, never shared.
LOCAL_ONLY_ARGS=( --exclude "*/_capture/*" --exclude "_capture/*" --exclude "s3-sync/.guard-seen/*" )
# Actionable failure when config.env predates the per-root sync model (2026-09-04).
[[ -r ./_config_check.sh ]] && source ./_config_check.sh
# Per-machine append-only record of this run (2026-09-16). Never fails the sync.
[[ -r ./_activity_log.sh ]] && source ./_activity_log.sh || true
[[ -r ./_queue_reconcile.sh ]] && source ./_queue_reconcile.sh || true
[[ -r ./_deletions.sh ]] && source ./_deletions.sh || true

DRYRUN="--dryrun"
DELETE=""
ALLOW_CLOBBER=0
ONLY_ROOTS=()
MARK_MERGED=()
_next_is_root=0
_next_is_merged=0
for a in "$@"; do
  if [[ "$_next_is_root" -eq 1 ]]; then ONLY_ROOTS+=( "$a" ); _next_is_root=0; continue; fi
  if [[ "$_next_is_merged" -eq 1 ]]; then MARK_MERGED+=( "$a" ); _next_is_merged=0; continue; fi
  case "$a" in
    --go)     DRYRUN="" ;;
    --delete) DELETE="--delete" ;;
    --allow-clobber) ALLOW_CLOBBER=1 ;;
    --root)   _next_is_root=1 ;;
    --root=*) ONLY_ROOTS+=( "${a#--root=}" ) ;;
    --mark-merged)   _next_is_merged=1 ;;
    --mark-merged=*) MARK_MERGED+=( "${a#--mark-merged=}" ) ;;
    *) echo "unknown arg: $a" >&2; exit 2 ;;
  esac
done
if [[ "$_next_is_root" -eq 1 ]]; then echo "--root needs a value" >&2; exit 2; fi
if [[ "$_next_is_merged" -eq 1 ]]; then echo "--mark-merged needs <root>/<path>" >&2; exit 2; fi

# --root restricts the sweep to the named root(s). `changes` is the only one that moves day
# to day, and a bare run stats all 18.
# ⚠️ Measured 2026-09-19, dry run on this machine: all 18 roots = 212s, --root changes = 123s.
# So this is a ~40% saving, NOT the order-of-magnitude one might expect — most of the cost is
# INSIDE `changes` (aws lists the whole bucket prefix and stats the whole local tree), not in
# the other 17 roots. Use it to trim the day-start/day-end checks; do not expect it to make
# them instant, and do not quote a bigger number than that without re-measuring.
# Names are validated against SYNC_ROOTS so a typo cannot silently sync nothing and report
# success.
if [[ ${#ONLY_ROOTS[@]} -gt 0 ]]; then
  for r in "${ONLY_ROOTS[@]}"; do
    _ok=0
    for s in "${SYNC_ROOTS[@]}"; do if [[ "$r" == "$s" ]]; then _ok=1; break; fi; done
    if [[ "$_ok" -ne 1 ]]; then
      echo "unknown root: $r" >&2
      echo "known roots: ${SYNC_ROOTS[*]}" >&2
      exit 2
    fi
  done
  SYNC_ROOTS=( "${ONLY_ROOTS[@]}" )
  echo ">>> scope: only root(s) ${SYNC_ROOTS[*]}"
fi

# Baton check (added 2026-08-12; SCOPED TO knowledge-graph/ 2026-09-10).
#
# What the baton protects: knowledge-graph/** — above all community_labels.json, whose
# ~100 community names are hand-authored and which NOTHING regenerates. Measured over two
# refreshes, only 37-48% of names survive even our own rebuild, so an overwrite is a real,
# unrecoverable loss. Two machines publishing that file destroy each other's work silently.
#
# ⚠️ What it must NOT block, and did until 2026-09-10: everything else. The check used to sit
# out here and gated the WHOLE sync, so a contributor could not push their own
# changes/sst-NNNN/ folders or even the refresh request that the contributor loop tells them
# to file. That contradicted FOR_NEW_JOINERS.md rules 1 and 4 and the REFRESH_OWNERSHIP.md
# role table, and was never caught because no contributor machine had ever existed. Ticket
# folders are partitioned by owner and were never the risk the baton was written for.
#
# So: resolve the holder once, enforce --delete as publisher-only, and let the per-root loop
# below refuse ONLY the knowledge-graph root. Dry runs are always allowed.
# See publisher.sh, REFRESH_OWNERSHIP.md, FOR_NEW_JOINERS.md § 4.
BATON_HOLDER=""
BATON_READ_OK=1
if [[ -z "$DRYRUN" ]]; then
  # ⚠️ Distinguish "the baton object does not exist" from "the read failed". This inline
  # read used to be `2>/dev/null || echo ""`, so ANY failure — above all an expired SSO
  # token — came back as an empty holder and printed "no publisher baton is set in the
  # bucket". That is the SAME defect publisher.sh was hardened against on 2026-09-08; the
  # fix was applied there and not here, and this site went on lying for nine days.
  # Observed 2026-09-17 05:55Z: token expired overnight, and the push announced that
  # nobody held a baton this machine demonstrably holds.
  _baton_out="$(aws s3 cp "s3://$BUCKET/$PREFIX/_publisher.json" - \
                --profile "$PROFILE" --region "$REGION" 2>&1)" && _baton_rc=0 || _baton_rc=$?
  if [[ $_baton_rc -eq 0 ]]; then
    BATON_HOLDER="$(printf '%s' "$_baton_out" \
      | python3 -c "import json,sys;print(json.load(sys.stdin).get('holder') or '')" 2>/dev/null || echo "")"
  elif grep -qiE '(404)|(Not Found)|(NoSuchKey)|(does not exist)' <<<"$_baton_out"; then
    BATON_HOLDER=""          # genuinely never claimed — the only benign failure
  else
    BATON_READ_OK=0          # could not tell; say so rather than inventing an answer
  fi
  if [[ -n "$DELETE" && "$MACHINE_ROLE" != "publisher" ]]; then
    echo "REFUSED: --delete requires MACHINE_ROLE=publisher (this machine: $MACHINE_ROLE)." >&2
    exit 1
  fi
fi

# May this machine publish the knowledge-graph root right now?
# Returns 0 (yes) or 1 (no, with the reason on stderr). A dry run always returns 0.
kg_push_allowed() {
  [[ -n "$DRYRUN" ]] && return 0
  if [[ "$BATON_READ_OK" -eq 0 ]]; then
    echo "  SKIPPED knowledge-graph/: could NOT read the publisher baton — this is not" >&2
    echo "    'nobody holds it'. The read itself failed (expired token, denied, no network)." >&2
    echo "    Re-login and try again:  aws sso logout && aws sso login" >&2
    return 1
  fi
  if [[ -z "$BATON_HOLDER" ]]; then
    echo "  SKIPPED knowledge-graph/: no publisher baton is set in the bucket." >&2
    echo "    a publisher must run: ./publisher.sh claim \"<why>\"" >&2
    return 1
  fi
  if [[ "$BATON_HOLDER" != "$MACHINE_NAME" ]]; then
    echo "  knowledge-graph/: '$BATON_HOLDER' holds the publisher baton; this machine is '$MACHINE_NAME'." >&2
    echo "    The graph and its names are publisher-only, so only refresh_queue/ is pushed from here." >&2
    echo "    This is expected on a contributor machine and is NOT an error." >&2
    return 1
  fi
  return 0
}

ACTLOG="$(mktemp)"
_act_status="failed"
_act_finish() {
  if declare -f activity_log >/dev/null 2>&1; then
    activity_log "push" "$([[ -n "$DRYRUN" ]] && echo dry || echo go)" \
                 "$([[ -n "$DELETE" ]] && echo 1 || echo 0)" \
                 "$_act_status" "$(activity_count "$ACTLOG")" \
                 "$SYNC_START" "${ONLY_ROOTS[*]+${ONLY_ROOTS[*]}}"
    # ⚠️ Now re-upload the ledger. The sync above uploaded it BEFORE this record existed, so
    # the bucket copy never contains the push that carried it — which means teammates could
    # see every dry run and never the real push. Measured 2026-09-17: a colleague's first
    # push moved 103 objects and his published ledger showed only three dry runs.
    # The single most useful fact in the ledger was the one it structurally could not carry.
    if [[ -z "$DRYRUN" && "$_act_status" == "ok" && -n "${MACHINE_NAME:-}" ]]; then
      aws s3 cp "$ACTIVITY_DIR/${MACHINE_NAME}.jsonl" \
        "s3://$BUCKET/$PREFIX/changes/s3-sync/_activity/${MACHINE_NAME}.jsonl" \
        --profile "$PROFILE" --region "$REGION" --quiet 2>/dev/null || true
    fi
  fi
  rm -f "$ACTLOG"
  rm -f "${DELETIONS_FILE:-}" "${DELETIONS_FILE:-}".keys.* 2>/dev/null   # deletion list + bucket-listing caches
  [[ -n "${GUARD_TMP:-}" ]] && rm -rf "$GUARD_TMP"
  return 0
}
trap _act_finish EXIT

if [[ -n "$DRYRUN" ]]; then
  echo ">>> DRY RUN (nothing uploaded). Re-run with --go to apply."
fi
# A dry run only lists and compares, so it needs READ access only. Using the write profile for it
# made `/day start` (which opens with a push dry run) exit 255 on a read-only joiner's first day
# (joiner review 2026-10-05). A real push still uses PROFILE and fails loudly without write.
SYNC_PROFILE="$PROFILE"
[[ -n "$DRYRUN" ]] && SYNC_PROFILE="${READ_PROFILE:-$PROFILE}"

# Portable md5: Linux has md5sum, stock macOS has `md5 -q`. Without a fallback the hub guard
# below could not prove a file identical on a Mac and refused pushes of files we had just pulled.
_md5() {
  if command -v md5sum >/dev/null 2>&1; then md5sum "$1" 2>/dev/null | awk '{print $1}'
  elif command -v md5 >/dev/null 2>&1; then md5 -q "$1" 2>/dev/null
  else python3 -c "import hashlib,sys;print(hashlib.md5(open(sys.argv[1],'rb').read()).hexdigest())" "$1" 2>/dev/null
  fi
}

echo ">>> $LOCAL_DATA  ->  s3://$BUCKET/$PREFIX  (profile=$SYNC_PROFILE, machine=$MACHINE_NAME)"

# ─── Overwrite guard for shared hub files (2026-09-19) ──────────────────────────────
#
# `aws s3 sync` is last-writer-wins with no merge, and the push direction had NO guard at
# all: the pull has snapshotted everything it would replace since 2026-09-17, but a push
# would silently destroy a colleague's NEWER bucket copy and report success. Measured
# 2026-09-18 — two files lost in a single push four minutes after a teammate closed his
# day: `changes/STATUS.md` (his whole evening section, 11 lines) and his activity ledger
# (50 lines -> 14). Nothing on THIS machine looked wrong afterwards, which is why it went
# a full day unnoticed. Both were recovered only because bucket versioning is enabled, and
# that expires at 30 days.
#
# The check: for the handful of multi-author hub files, compare the bucket's LastModified
# against the most recent successful --go sync THIS machine recorded. If the bucket copy is
# newer than anything we did, somebody else wrote it after we last saw it, and uploading
# ours would drop their edit. Abort rather than warn — a warning in a 60-line dry run is
# exactly what got missed.
_last_own_sync_ts() {
  local f="${ACTIVITY_DIR:-./_activity}/${MACHINE_NAME}.jsonl"
  [[ -r "$f" ]] || return 0
  python3 - "$f" <<'PY' 2>/dev/null || true
import json, sys
best = ""
for line in open(sys.argv[1], encoding="utf-8"):
    line = line.strip()
    if not line:
        continue
    try:
        r = json.loads(line)
    except Exception:
        continue
    # Only a real transfer proves we SAW the bucket state. A dry run touches nothing.
    if r.get("mode") == "go" and r.get("status") == "ok" and r.get("op") in ("pull", "push"):
        # Guard v2: the START of the run when recorded — a bucket write during our run was not seen by it.
        ts = (r.get("start") or r.get("ts") or "")[:19]
        if ts > best:
            best = ts
print(best)
PY
}

hub_overwrite_guard() {
  # No --go sync on record (a renamed machine, a new joiner, a ledger holding only dry runs) means
  # we cannot know which bucket copies we have seen. Treat every one as unseen: the content check
  # below still lets a byte-identical copy through, and anything that differs is refused. Skipping
  # here instead let a first push overwrite every hub file unchecked.
  local since; since="$(_last_own_sync_ts)"
  local since_label="$since"
  if [[ -z "$since" ]]; then
    since_label="none"
    echo ">>> hub guard: no recorded --go sync for '$MACHINE_NAME' — every hub file that differs from the bucket will be refused."
  fi

  # The multi-author files. LEDGERS comes from config.env; the rest are hub files that
  # more than one machine edits on the same day.
  local -a hubs=()
  if [[ ${LEDGERS[@]+set} == set ]]; then hubs+=( "${LEDGERS[@]}" ); fi
  hubs+=( "changes/SHARP_EDGES.md" )
  local p
  for p in "$LOCAL_DATA"/changes/_PENDING_*.md "$LOCAL_DATA"/changes/_RESUME_*.md; do
    if [[ -e "$p" ]]; then hubs+=( "changes/$(basename "$p")" ); fi
  done

  local -a collided=()
  local rel head bm etag lmd5
  for rel in "${hubs[@]}"; do
    [[ -f "$LOCAL_DATA/$rel" ]] || continue          # not ours to push
    head="$(aws s3api head-object --bucket "$BUCKET" --key "$PREFIX/$rel" \
              --profile "$SYNC_PROFILE" --region "$REGION" \
              --query '[LastModified,ETag]' --output text 2>/dev/null || true)"
    if [[ -z "$head" ]]; then continue; fi                    # absent in the bucket: nothing to lose
    bm="$(awk '{print $1}' <<<"$head")"
    etag="$(awk '{print $2}' <<<"$head" | tr -d '"')"
    if [[ -z "$bm" || "$bm" == "None" ]]; then continue; fi
    bm="${bm:0:19}"
    if [[ -n "$since" && ! "$bm" > "$since" ]]; then continue; fi   # we have seen this copy

    # ⚠️ The timestamp alone gives a FALSE POSITIVE on the commonest case there is: you pulled
    # the newer copy minutes ago and hold it byte-for-byte, but your ledger has no record of a
    # --go pull (an old data-pull.sh, a --no-snapshot run, a first day on the machine). The
    # guard would then refuse a push that could not possibly destroy anything, on files the
    # user had literally just fetched — which is how a guard trains people to reach for
    # --allow-clobber. So ask the real question: would uploading actually CHANGE the object?
    # ETag is the md5 for a single-part upload; a multipart one contains "-", and there we
    # fall back to the timestamp because we cannot cheaply compare.
    if [[ "$etag" != *-* ]]; then
      lmd5="$(_md5 "$LOCAL_DATA/$rel")"
      if [[ -n "$lmd5" && "$lmd5" == "$etag" ]]; then continue; fi   # identical: nothing to lose
    fi
    collided+=( "$rel  (bucket $bm  >  our last sync $since_label)" )
  done

  if [[ ${#collided[@]} -eq 0 ]]; then return 0; fi

  echo "" >&2
  echo "⛔ REFUSED: ${#collided[@]} shared hub file(s) changed in the bucket since this machine last synced." >&2
  printf '     %s\n' "${collided[@]}" >&2
  echo "" >&2
  if [[ -z "$since" ]]; then
    echo "   This machine has no recorded --go sync, so it has never been shown these copies." >&2
    echo "   Pull first (./data-pull.sh --go — it snapshots what it replaces), merge, then push." >&2
  fi
  echo "   Someone else edited them after you last pulled. Pushing now would REPLACE their" >&2
  echo "   version with yours — silently, and with no snapshot on this side." >&2
  echo "   These are shared files: the answer is a MERGE, not a winner." >&2
  echo "" >&2
  echo "   1. See what theirs says:" >&2
  echo "      aws s3 cp s3://$BUCKET/$PREFIX/<file> - --profile $PROFILE | diff - $LOCAL_DATA/<file>" >&2
  echo "   2. Fold anything of theirs that you lack into your local copy, then re-run." >&2
  echo "   3. Only if you are certain yours supersedes theirs:  $0 --go --allow-clobber" >&2
  echo "      (bucket versioning can recover the loser for 30 days, if anyone notices.)" >&2
  return 1
}

if [[ "$ALLOW_CLOBBER" -eq 1 ]]; then
  echo ">>> hub guard: DISABLED by --allow-clobber."
elif [[ -r ./_sync_guard.py ]] && command -v python3 >/dev/null 2>&1; then
  # Guard v2 (below) covers the hub files too, with one difference the user chose on 2026-11-26: a hub file the
  # bucket changed that we NEVER touched is skipped and reported like any other stale file, not refused. A hub file
  # edited on both sides is still refused with exit 4. This function stays as the fallback when v2 cannot run.
  :
elif ! hub_overwrite_guard; then
  # A dry run uploads nothing, so it reports and continues; only a real push is stopped.
  if [[ -z "$DRYRUN" ]]; then
    _act_status="refused"
    exit 4
  fi
  echo ">>> (dry run — continuing so you can still see the file list)" >&2
fi

# Per-root sync (2026-09-04). aws s3 sync stats the WHOLE source tree before applying
# any --exclude, so pointing it at data/ pays for 20k node_modules files it will never
# upload. Walking only the roots in scope keeps purely-local trees free. JUNK_ARGS still
# runs last as the backstop for junk that lives INSIDE a synced root.
# Before the sync, so an already-consumed request is not pushed back (_queue_reconcile.sh).
# ── DELETIONS FROM THE PUBLISHER (2026-10-10) ────────────────────────────────
# A file deleted on purpose (delete.sh) must never be uploaded again — that is how a deleted 176 MB recording came
# back twice. Without the list we cannot know what not to upload, so a REAL push refuses (exit 5); a dry run warns.
# Design: README.md, point 6 ("Deleted on purpose")
DEL_OK=0
if declare -f deletions_fetch >/dev/null 2>&1; then
  if deletions_fetch "$SYNC_PROFILE" && _tomb="$(deletions_py tombstoned)"; then
    DEL_OK=1
    _here=0; _names=""
    while IFS= read -r _p; do
      [[ -n "$_p" && -f "$LOCAL_DATA/$_p" ]] || continue
      _here=$((_here+1)); _names+="       $_p"$'\n'
    done <<<"$_tomb"
    if [[ $_here -gt 0 ]]; then
      echo ">>> not uploading $_here file(s) deleted upstream (./delete.sh --list for why):"
      printf '%s' "$_names"
    fi
  elif [[ -z "$DRYRUN" ]]; then
    _act_status="refused"
    echo "⛔ REFUSED: cannot read the deletion list, so this push cannot know which files must not be uploaded." >&2
    exit 5
  else
    echo ">>> ⚠️  deletion list unreadable — a real push would refuse (exit 5)." >&2
  fi
fi
declare -f reconcile_refresh_queue >/dev/null 2>&1 && reconcile_refresh_queue "$DRYRUN"
KG_RESTRICTED=0
KG_ALLOWED=""

# Deletion excludes for one root (sets DEL_EXCL). Aborts the push if they cannot be built.
_del_for_root() {
  DEL_EXCL=()
  if [[ $DEL_OK -eq 1 ]]; then
    deletions_exclude_args "$1" push || {
      echo "⛔ deletion excludes for $1 failed — aborting push." >&2
      exit 1
    }
  fi
}

# _root_args <root>  ->  ROOT_ARGS (every filter this root's sync uses, in order) + ROOT_RESTRICTED (0|1).
# Guard v2 (2026-11-26): built ONCE per root and used by both the guard pass and the sync pass, so the guard
# classifies exactly the files the sync would upload — never a file the filters already keep out.
_root_args() {
  local root="$1" fvar
  ROOT_ARGS=(); ROOT_RESTRICTED=0
  # ⚠️ A contributor is blocked from publishing the GRAPH, never from the refresh QUEUE.
  # refresh_queue/ is the contributor loop's mailbox: kg_refresh.sh writes the request there
  # and the whole coordination model depends on it reaching the bucket. Skipping the root
  # wholesale (as this did between 09:18 and 10:15 on 2026-09-10) silently swallowed the
  # request — created locally, never pushed, publisher never sees it. Caught by simulating
  # the loop, not by reading the code. One file per request, distinct keys, so it is safe
  # under last-writer-wins; --delete is never applied here.
  if [[ "$root" == "knowledge-graph" ]]; then
    if [[ -z "$KG_ALLOWED" ]]; then
      if kg_push_allowed; then KG_ALLOWED=1; else KG_ALLOWED=0; fi
    fi
    if [[ "$KG_ALLOWED" -eq 0 ]]; then
      ROOT_ARGS=( --exclude "*" --include "refresh_queue/*" "${JUNK_ARGS[@]}" "${LOCAL_ONLY_ARGS[@]}"
                  ${DEL_EXCL[@]+"${DEL_EXCL[@]}"} )
      ROOT_RESTRICTED=1
      return 0
    fi
  fi
  fvar="FILTERS_${root//-/_}"
  # `declare -n` (nameref) is bash 4.3+. Stock macOS ships bash 3.2, where it is an
  # "invalid option" and the sync dies on the first root -- after validate.sh has
  # already printed MACHINE READY. Expand the named array indirectly instead. The
  # ${a[@]+"${a[@]}"} guard is needed because most FILTERS_* are EMPTY arrays and
  # `set -u` treats "${empty[@]}" as unbound on bash < 4.4.
  filters=()
  eval "filters=( \${$fvar[@]+\"\${$fvar[@]}\"} )"

  # ⚠️⚠️ NEVER upload another machine's activity ledger. Each ledger is append-only and
  # its OWNING machine is the only writer; our copy of someone else's is whatever we last
  # pulled, i.e. always stale. `aws s3 sync` transfers on a size difference in EITHER
  # direction, so pushing our stale copy ROLLS THEIR AUDIT TRAIL BACK.
  #
  # Measured 2026-09-18: a teammate closed his day at 17:42 and his published ledger grew
  # to 9,144 bytes / 50 lines. Our push at 17:46:43 replaced it with the 2,557-byte / 14-line
  # copy we had pulled that morning, erasing every record of his day — including the two
  # --go pushes that carried his work. The same thing had already happened at 08:31.
  # It read as "he never closed his day". He had.
  #
  # data-pull.sh has excluded OUR OWN ledger from download since 2026-09-17 for exactly this
  # reason; the mirror-image exclusion on the push side was simply missing. Ours still goes
  # up (and _act_finish re-uploads it afterwards, so the run that carried it is recorded).
  push_only=()
  if [[ "$root" == "changes" && -n "${MACHINE_NAME:-}" ]]; then
    push_only=( --exclude "s3-sync/_activity/*.jsonl"
                --include "s3-sync/_activity/${MACHINE_NAME}.jsonl" )
  fi
  # Shared knowledge (2026-10-31): one writer per file, enforced here. Each machine pushes only
  # its owner's items and its own client-name files; the consolidation overlay and the folder
  # READMEs only from the publisher. Without this, the stale copy of a colleague's item we
  # pulled this morning would be pushed back over his newer edit — the 09-18 failure again.
  if [[ "$root" == "changes" ]]; then
    _kc="$LOCAL_DATA/changes/tools/knowledge_capture/knowledge_capture.py"
    _kowner="$(python3 "$_kc" owner 2>/dev/null || true)"
    _kmach="$(python3 "$_kc" machine 2>/dev/null || true)"   # file-name-safe form of MACHINE_NAME
    push_only+=( --exclude "knowledge/*" --exclude "sanitise-names.d/*" )
    [[ -n "$_kowner" ]] && push_only+=( --include "knowledge/${_kowner}/*.md" )
    [[ -n "$_kmach" ]] && push_only+=( --include "sanitise-names.d/*-${_kmach}.txt"
                                       --include "sanitise-names.d/*-${_kmach}-*.txt" )
    [[ "$MACHINE_ROLE" == "publisher" ]] && push_only+=( --include "knowledge/_consolidation/*.md"
                                                        --include "knowledge/README.md" )
    unset _kc _kowner _kmach
  fi
  # LOCAL_ONLY_ARGS repeated last: a later --include above must never re-admit _capture/.
  ROOT_ARGS=( ${filters[@]+"${filters[@]}"} "${JUNK_ARGS[@]}" "${LOCAL_ONLY_ARGS[@]}"
              ${push_only[@]+"${push_only[@]}"} "${LOCAL_ONLY_ARGS[@]}" ${DEL_EXCL[@]+"${DEL_EXCL[@]}"} )
  unset filters push_only
  return 0
}

# ─── Overwrite guard v2: every key under the synced roots (2026-11-26) ────────────────
#
# The hub guard above covers seven files. Every other key was last-writer-wins, and between 11-20 and 11-24 a
# machine that had not pulled pushed its stale copies of a teammate's ticket docs back over his edits three times
# (a teammate's incident review, 2026-11-25). Nothing on the pushing machine looked wrong.
#
# One list-objects-v2 per root gives LastModified + ETag for every key; _sync_guard.py classifies each key the
# bucket changed since this machine last saw it (base record in .guard-seen/<machine>.tsv, else the START of the
# last successful --go pull):
#   we did not touch it  -> our copy is merely STALE: skipped (--exclude) and reported, the rest of the push goes on
#   we edited it too     -> a real two-sided edit: REFUSED (exit 4) — merge, then --mark-merged <root>/<path>
# Byte-identical copies are never a collision. --allow-clobber uploads the refused set (stale files stay skipped).
GUARD_PY="./_sync_guard.py"
GUARD_ON=0
if [[ -r "$GUARD_PY" ]] && command -v python3 >/dev/null 2>&1; then GUARD_ON=1; fi
[[ -n "${GUARD_SKEW_MARGIN:-}" ]] && export GUARD_SKEW_MARGIN     # optional override from config.env (seconds)
GUARD_TMP="$(mktemp -d)"                       # removed by _act_finish
GUARD_MANIFEST="./.guard-seen/${MACHINE_NAME}.tsv"   # local only: .tsv is in no FILTERS include list
_guard_common=( --bucket "$BUCKET" --prefix "$PREFIX" --profile "$SYNC_PROFILE" --region "$REGION"
                --local "$LOCAL_DATA" --ledger "${ACTIVITY_DIR:-./_activity}/${MACHINE_NAME}.jsonl"
                --manifest "$GUARD_MANIFEST"
                --exempt "changes/s3-sync/_activity/${MACHINE_NAME}.jsonl" )   # our own ledger: single writer
# More than one root in scope: list the whole prefix ONCE (6 s for 14k keys) instead of once per root (~2 s each).
[[ ${#SYNC_ROOTS[@]} -gt 1 ]] && _guard_common+=( --cache "$GUARD_TMP/listing.json" )
[[ -z "$DRYRUN" ]] && _guard_common+=( --write )

if [[ ${#MARK_MERGED[@]} -gt 0 ]]; then
  [[ $GUARD_ON -eq 1 ]] || { echo "--mark-merged needs $GUARD_PY and python3" >&2; exit 2; }
  _mm=()
  for _k in "${MARK_MERGED[@]}"; do _mm+=( --key "$_k" ); done
  _mo="$(python3 "$GUARD_PY" resolve "${_guard_common[@]}" "${_mm[@]}")" || { printf '%s\n' "$_mo" >&2; echo "⛔ --mark-merged failed" >&2; exit 1; }
  while IFS=$'\t' read -r _k _a _b; do
    [[ "$_k" == RESOLVED ]] && echo ">>> marked merged (the bucket copy now counts as seen): $_a"
    [[ "$_k" == WOULD-RESOLVE ]] && echo ">>> dry run: would mark merged $_a (nothing recorded; repeat with --go)"
  done <<<"$_mo"
fi

GUARD_CONFLICTS=()
GUARD_STALE=0
GUARD_FAIL=0
if [[ $GUARD_ON -eq 1 ]]; then
  echo ">>> overwrite guard: what changed in the bucket since this machine last saw it"
  _i=0
  for root in "${SYNC_ROOTS[@]}"; do
    _i=$((_i+1))
    _del_for_root "$root"; _root_args "$root"
    : > "$GUARD_TMP/excl.$_i"
    python3 "$GUARD_PY" push "${_guard_common[@]}" --root "$root" -- ${ROOT_ARGS[@]+"${ROOT_ARGS[@]}"} \
      > "$GUARD_TMP/out.$_i" 2> "$GUARD_TMP/err.$_i" && _grc=0 || _grc=$?
    while IFS=$'\t' read -r _k _a _b _c; do
      case "$_k" in
        SINCE) [[ "$_b" == none ]] && echo "    $_a: no recorded --go pull on this machine — every differing file counts as a two-sided edit" ;;
        STALE)
          GUARD_STALE=$((GUARD_STALE+1)); printf '%s\n' "$_b" >> "$GUARD_TMP/excl.$_i"
          [[ $GUARD_STALE -le 25 ]] && echo "    skip  $root/$_a  (changed in the bucket, untouched here)"
          ;;
        CONFLICT) GUARD_CONFLICTS+=( "$root/$_a  ($_c)" ) ;;
        ERROR) GUARD_FAIL=1; echo "⛔ guard: $_b" >&2 ;;
      esac
    done < "$GUARD_TMP/out.$_i"
    if [[ $_grc -ne 0 && $GUARD_FAIL -eq 0 ]]; then
      GUARD_FAIL=1; tail -3 "$GUARD_TMP/err.$_i" | sed 's/^/   /' >&2
    fi
    # Windows/Git Bash argv is small: too many skips means "pull first", not a 30 KB command line.
    _bytes="$(wc -c < "$GUARD_TMP/excl.$_i" | tr -d ' ')"
    _cap=400000; declare -f _del_excl_argv_cap >/dev/null 2>&1 && _cap="$(_del_excl_argv_cap)"
    if [[ $((_bytes * 2)) -gt $_cap ]]; then
      GUARD_FAIL=1
      echo "⛔ guard: $root has too many stale files to skip one by one ($_bytes bytes of excludes). Pull first: ./data-pull.sh --go" >&2
    fi
  done
  [[ $GUARD_STALE -gt 25 ]] && echo "    ... and $((GUARD_STALE-25)) more"
  if [[ $GUARD_STALE -gt 0 ]]; then
    echo ">>> $GUARD_STALE stale file(s) NOT uploaded: someone changed them after this machine last pulled, and"
    echo "    this machine did not. Uploading ours would revert theirs. ./data-pull.sh --go brings their version."
  fi
  if [[ $GUARD_FAIL -eq 1 ]]; then
    if [[ -z "$DRYRUN" ]]; then
      _act_status="refused"
      echo "⛔ REFUSED: the overwrite guard could not run (see above), so this push cannot know what it would overwrite." >&2
      echo "   If the token expired: aws sso logout && aws sso login" >&2
      exit 4
    fi
    echo ">>> ⚠️  overwrite guard failed — a real push would refuse (exit 4)." >&2
  fi
  if [[ ${#GUARD_CONFLICTS[@]} -gt 0 ]]; then
    if [[ "$ALLOW_CLOBBER" -eq 1 ]]; then
      echo ">>> --allow-clobber: uploading ${#GUARD_CONFLICTS[@]} file(s) edited on both sides — theirs is REPLACED:"
      printf '     %s\n' "${GUARD_CONFLICTS[@]}"
    else
      echo "" >&2
      echo "⛔ REFUSED: ${#GUARD_CONFLICTS[@]} file(s) were edited BOTH here and in the bucket since this machine last pulled:" >&2
      printf '     %s\n' "${GUARD_CONFLICTS[@]}" >&2
      echo "" >&2
      echo "   Pushing would replace their edit with yours. The answer is a MERGE, not a winner:" >&2
      echo "   1. See theirs:  aws s3 cp s3://$BUCKET/$PREFIX/<root>/<path> - --profile $PROFILE | diff - $LOCAL_DATA/<root>/<path>" >&2
      echo "   2. Fold what they added into your copy." >&2
      echo "   3. Mark it merged and push:  $0 --go --mark-merged <root>/<path>" >&2
      echo "      (--allow-clobber uploads ALL of them unmerged; bucket versioning keeps theirs for 30 days.)" >&2
      if [[ -z "$DRYRUN" ]]; then
        _act_status="refused"
        exit 4
      fi
      echo ">>> (dry run — continuing so you can still see the file list)" >&2
    fi
  fi
else
  echo ">>> ⚠️  overwrite guard v2 not available ($GUARD_PY or python3 missing) — only hub files are checked." >&2
fi

_i=0
for root in "${SYNC_ROOTS[@]}"; do
  _i=$((_i+1))
  _del_for_root "$root"; _root_args "$root"
  GX=()
  if [[ -f "$GUARD_TMP/excl.$_i" ]]; then
    while IFS= read -r _p; do [[ -n "$_p" ]] && GX+=( --exclude "$_p" ); done < "$GUARD_TMP/excl.$_i"
  fi
  _rlog="$GUARD_TMP/sync.$_i"
  if [[ $ROOT_RESTRICTED -eq 1 ]]; then
    echo ">>> $root  (refresh_queue/ only — the publisher owns the rest)"
    aws s3 sync "$LOCAL_DATA/$root" "s3://$BUCKET/$PREFIX/$root" \
      --profile "$SYNC_PROFILE" --region "$REGION" \
      ${ROOT_ARGS[@]+"${ROOT_ARGS[@]}"} ${GX[@]+"${GX[@]}"} \
      $DRYRUN | tee -a "$ACTLOG" "$_rlog"
    KG_RESTRICTED=1
  else
    echo ">>> $root"
    aws s3 sync "$LOCAL_DATA/$root" "s3://$BUCKET/$PREFIX/$root" \
      --profile "$SYNC_PROFILE" --region "$REGION" \
      ${ROOT_ARGS[@]+"${ROOT_ARGS[@]}"} ${GX[@]+"${GX[@]}"} \
      $DELETE $DRYRUN | tee -a "$ACTLOG" "$_rlog"
  fi
  # What we just uploaded becomes this machine's base for those keys, so our own upload is never mistaken
  # for a teammate's edit on the next run.
  if [[ -z "$DRYRUN" && $GUARD_ON -eq 1 ]]; then
    python3 "$GUARD_PY" record "${_guard_common[@]}" --log "$_rlog" --dir push >/dev/null \
      || echo "⚠️  guard: could not record the uploads of $root" >&2
  fi
done


if [[ "$KG_RESTRICTED" -eq 1 ]]; then
  echo ">>> done — every root pushed; knowledge-graph/ limited to refresh_queue/ (see above)."
fi

_act_status="ok"
