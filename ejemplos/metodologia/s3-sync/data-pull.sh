#!/usr/bin/env bash
# Pull S3 -> local data/ (only changed files, scoped to docs + KG).
#
# Usage:
#   ./data-pull.sh            # dry-run preview (safe; shows what WOULD download)
#   ./data-pull.sh --go       # actually download
#   ./data-pull.sh --go --delete   # also remove local files deleted on S3
#   ./data-pull.sh --go --allow-clobber   # also overwrite files edited here since the last pull (snapshot kept)
#
# --delete makes local mirror S3 exactly; omit it to only add/update (safer:
# keeps local-only work-in-progress that isn't on S3 yet).
set -euo pipefail
cd "$(dirname "$0")"
# When this run STARTED (guard v2) — logged as `start`; see data-push.sh.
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
[[ -r ./_deletions.sh ]] && source ./_deletions.sh || true
[[ -r ./_queue_reconcile.sh ]] && source ./_queue_reconcile.sh || true

DRYRUN="--dryrun"
DELETE=""
SNAPSHOT=1
ALLOW_CLOBBER=0
ONLY_ROOTS=()
_next_is_root=0
for a in "$@"; do
  if [[ "$_next_is_root" -eq 1 ]]; then ONLY_ROOTS+=( "$a" ); _next_is_root=0; continue; fi
  case "$a" in
    --go)     DRYRUN="" ;;
    --delete) DELETE="--delete" ;;
    --no-snapshot) SNAPSHOT=0 ;;
    --allow-clobber) ALLOW_CLOBBER=1 ;;
    --root)   _next_is_root=1 ;;
    --root=*) ONLY_ROOTS+=( "${a#--root=}" ) ;;
    *) echo "unknown arg: $a" >&2; exit 2 ;;
  esac
done
if [[ "${_next_is_root:-0}" -eq 1 ]]; then echo "--root needs a value" >&2; exit 2; fi

# --root restricts the sweep to the named root(s) — see the same block in data-push.sh for the
# measured saving (~40%, not order-of-magnitude: most of the cost is inside `changes`).
# Validated against SYNC_ROOTS so a typo cannot silently sync nothing and report success.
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

ACTLOG="$(mktemp)"
_act_status="failed"
_act_finish() {
  if declare -f activity_log >/dev/null 2>&1; then
    activity_log "pull" "$([[ -n "$DRYRUN" ]] && echo dry || echo go)" \
                 "$([[ -n "$DELETE" ]] && echo 1 || echo 0)" \
                 "$_act_status" "$(activity_count "$ACTLOG")" \
                 "$SYNC_START" "${ONLY_ROOTS[*]+${ONLY_ROOTS[*]}}"
  fi
  rm -f "$ACTLOG"
  [[ -n "${GUARD_TMP:-}" ]] && rm -rf "$GUARD_TMP"
  # The snapshot block below also needs a temp file cleaned up. It used to install its own
  # `trap ... EXIT`, which SILENTLY REPLACED this one — bash keeps only one EXIT trap. Since
  # that block runs only on --go, every real pull stopped being recorded while dry runs kept
  # logging, so activity.sh showed a "last pull" that was only ever a dry run. Clean it up
  # from here instead; never add a second EXIT trap to this script.
  [[ -n "${_plan:-}" ]] && rm -f "$_plan"
  rm -f "${DELETIONS_FILE:-}" "${DELETIONS_FILE:-}".keys.* 2>/dev/null   # deletion list + bucket-listing caches
  return 0
}
trap _act_finish EXIT

if [[ -n "$DRYRUN" ]]; then
  echo ">>> DRY RUN (nothing downloaded). Re-run with --go to apply."
fi
# Append-only ledger check (2026-09-04). Runs BEFORE the sync so you see what an
# incoming copy is missing while your local copy is still intact. Advisory: never
# blocks, never edits. See ledger_check.sh for why, and for the 30-day recovery window.
if [[ -x ./ledger_check.sh ]]; then
  echo ">>> ledger check (append-only files)"
  ./ledger_check.sh --quiet || true
fi

echo ">>> s3://$BUCKET/$PREFIX  ->  $LOCAL_DATA  (profile=$READ_PROFILE)"

# ── DELETIONS FROM THE PUBLISHER (2026-10-10) ────────────────────────────────
# Files deleted on purpose (delete.sh) are moved aside here — never rm-ed — and never pulled back.
# Design: README.md, point 6 ("Deleted on purpose"). An unreadable list is reported, never treated as empty.
DEL_OK=0
if declare -f deletions_fetch >/dev/null 2>&1; then
  if deletions_fetch "$READ_PROFILE" && deletions_py tombstoned >/dev/null; then
    DEL_OK=1
    deletions_apply_local "$LOCAL_DATA" "$LOCAL_DATA/_prepull/$(date -u +%Y%m%d-%H%M%S)" \
                          "$([[ -n "$DRYRUN" ]] && echo dry || echo go)"
  else
    echo ">>> ⚠️  deletion list UNREADABLE — files deleted upstream are not handled on this pull." >&2
  fi
fi

# ── PRE-PULL SNAPSHOT + DIVERGENCE GUARD (2026-09-17) ────────────────────────
# ⚠️⚠️ `aws s3 sync` transfers on a SIZE DIFFERENCE, not only when the remote copy is
# newer, so a pull OVERWRITES local work that is newer than the bucket's — silently, with
# no --delete involved. It bit three times on the first two-machine day: this machine's
# hub files, a teammate's ticket docs (via case-colliding keys), and — while being written
# — THIS SCRIPT, whose unpushed guard code a pull replaced with the bucket's older copy.
#
# So: dry-run first, snapshot every local file the pull is about to replace, and print it.
# A pull becomes reversible instead of destructive. Skip with --no-snapshot.
# Every planned download as "<root>/<rel>" under LOCAL_DATA, one per line.
# ⚠️ Not `grep 'download: s3://[^ ]+ to .*'`: that dropped every key with a space (2,737 of 6,129
# keys on 2026-10-05), so those files were neither snapshotted nor collision-checked. Keys can
# also contain " to ", so the split is the LAST " to " after which the
# destination ends with the same relative path as the source.
_planned_rels() {
  awk -v pre="download: s3://$BUCKET/$PREFIX/" '
    { i = index($0, pre); if (!i) next
      x = substr($0, i + length(pre)); n = length(x); hit = ""
      for (p = 1; p <= n - 3; p++) {
        if (substr(x, p, 4) != " to ") continue
        src = substr(x, 1, p - 1); dst = substr(x, p + 4)
        rel = substr(src, index(src, "/") + 1)
        if (length(dst) >= length(rel) && substr(dst, length(dst) - length(rel) + 1) == rel) hit = src
      }
      if (hit != "") print hit }' "$1"
}

# ── OVERWRITE GUARD v2 (2026-11-26) ──────────────────────────────────────────
# The snapshot below made a pull reversible, not safe: it still replaced local edits, and on 11-25 merging them
# back by hand took a teammate most of an afternoon. Now each file the pull plans to replace is classified
# (_sync_guard.py; base record in .guard-seen/<machine>.tsv, else the START of the last successful --go pull):
#   edited here, unchanged in the bucket -> KEEP local (the bucket copy is older), reported
#   edited here AND in the bucket        -> CONFLICT: local kept, reported, exit 6 after the rest is pulled
#   changed only in the bucket           -> pulled as today
# --allow-clobber restores the old behaviour (the snapshot is still taken).
GUARD_PY="./_sync_guard.py"
GUARD_ON=0
GUARD_AVAIL=0   # the classifier can run (used to record downloads even under --allow-clobber)
if [[ -r "$GUARD_PY" ]] && command -v python3 >/dev/null 2>&1; then GUARD_AVAIL=1; fi
if [[ "$ALLOW_CLOBBER" -eq 0 && $GUARD_AVAIL -eq 1 ]]; then GUARD_ON=1; fi
[[ -n "${GUARD_SKEW_MARGIN:-}" ]] && export GUARD_SKEW_MARGIN     # optional override from config.env (seconds)
GUARD_TMP="$(mktemp -d)"                       # removed by _act_finish
_guard_common=( --bucket "$BUCKET" --prefix "$PREFIX" --profile "$READ_PROFILE" --region "$REGION"
                --local "$LOCAL_DATA" --ledger "${ACTIVITY_DIR:-./_activity}/${MACHINE_NAME}.jsonl"
                --manifest "./.guard-seen/${MACHINE_NAME}.tsv"
                --exempt "changes/s3-sync/_activity/${MACHINE_NAME}.jsonl" )
# More than one root in scope: list the whole prefix ONCE (6 s for 14k keys) instead of once per root (~2 s each).
[[ ${#SYNC_ROOTS[@]} -gt 1 ]] && _guard_common+=( --cache "$GUARD_TMP/listing.json" )
GUARD_CONFLICTS=()
GUARD_KEPT=0
# _guard_pull <plan-file> <log|rels> [--write]: classify, write per-root exclude files, fill the counters.
_guard_pull() {
  local plan="$1" kind="$2" w="${3:-}" _k _a _b _c _root _rc
  local -a extra=()
  [[ -n "$w" ]] && extra=( --write )
  python3 "$GUARD_PY" pull "${_guard_common[@]}" --plan-"$kind" "$plan" ${extra[@]+"${extra[@]}"} \
    > "$GUARD_TMP/pull.out" 2> "$GUARD_TMP/pull.err" && _rc=0 || _rc=$?
  : > "$GUARD_TMP/held.list"
  while IFS=$'\t' read -r _k _a _b _c; do
    _root="${_a%%/*}"
    case "$_k" in
      KEEP)
        GUARD_KEPT=$((GUARD_KEPT+1)); printf '%s\n' "$_b" >> "$GUARD_TMP/excl.$_root"; printf '%s\n' "$_a" >> "$GUARD_TMP/held.list"
        echo "    keep  $_a  (edited here; the bucket copy is older)"
        ;;
      CONFLICT)
        GUARD_CONFLICTS+=( "$_a  ($_c)" ); printf '%s\n' "$_b" >> "$GUARD_TMP/excl.$_root"; printf '%s\n' "$_a" >> "$GUARD_TMP/held.list"
        ;;
      NOSINCE) echo "    $_a: $_b" ;;
      ERROR) echo "⛔ guard: $_b" >&2; _rc=3 ;;
    esac
  done < "$GUARD_TMP/pull.out"
  if [[ $_rc -ne 0 ]]; then tail -3 "$GUARD_TMP/pull.err" | sed 's/^/   /' >&2; fi
  return $_rc
}
_guard_conflict_report() {
  echo "" >&2
  echo "⛔ ${#GUARD_CONFLICTS[@]} file(s) were edited BOTH here and in the bucket since this machine last pulled." >&2
  echo "   Your copy was NOT overwritten:" >&2
  printf '     %s\n' "${GUARD_CONFLICTS[@]}" >&2
  echo "   Merge each one by hand:" >&2
  echo "     aws s3 cp s3://$BUCKET/$PREFIX/<root>/<path> - --profile $READ_PROFILE | diff - $LOCAL_DATA/<root>/<path>" >&2
  echo "   fold theirs into yours, then:  ./data-push.sh --go --mark-merged <root>/<path>" >&2
  echo "   (or take theirs wholesale:  ./data-pull.sh --go --allow-clobber — your copy goes to the snapshot)" >&2
}

SNAP=""
if [[ -z "$DRYRUN" && ( "$SNAPSHOT" -eq 1 || $GUARD_ON -eq 1 ) ]]; then
  SNAP="$LOCAL_DATA/_prepull/$(date -u +%Y%m%d-%H%M%S)"
  echo ">>> pre-pull check (dry run) — what this pull would overwrite"
  _plan="$(mktemp)"   # cleaned up by _act_finish — do NOT install an EXIT trap here
  for root in "${SYNC_ROOTS[@]}"; do
    fvar="FILTERS_${root//-/_}"
    filters=(); eval "filters=( \${$fvar[@]+\"\${$fvar[@]}\"} )"
    pull_only=()
    if [[ "$root" == "changes" && -n "${MACHINE_NAME:-}" ]]; then
      pull_only=( --exclude "s3-sync/_activity/${MACHINE_NAME}.jsonl" )
    fi
    DEL_EXCL=()
    if [[ $DEL_OK -eq 1 ]]; then
      deletions_exclude_args "$root" pull || {
        echo "⛔ deletion excludes for $root failed — aborting pull." >&2
        exit 1
      }
    fi
    aws s3 sync "s3://$BUCKET/$PREFIX/$root" "$LOCAL_DATA/$root" \
      --profile "$READ_PROFILE" --region "$REGION" \
      ${filters[@]+"${filters[@]}"} "${JUNK_ARGS[@]}" "${LOCAL_ONLY_ARGS[@]}" \
      ${pull_only[@]+"${pull_only[@]}"} ${DEL_EXCL[@]+"${DEL_EXCL[@]}"} \
      $DELETE --dryrun 2>/dev/null >> "$_plan" || true
    unset filters pull_only
  done

  if [[ $GUARD_ON -eq 1 ]]; then
    echo ">>> overwrite guard: files edited here since the last pull"
    if ! _guard_pull "$_plan" log --write; then
      _act_status="refused"
      echo "⛔ REFUSED: the overwrite guard could not run, so this pull cannot tell which local edits it would destroy." >&2
      echo "   If the token expired: aws sso logout && aws sso login.  To pull anyway: --allow-clobber (snapshot kept)." >&2
      exit 4
    fi
    # Close the check-to-sync window (review 2026-11-27): the real sync below downloads ONLY the files this check
    # classified. A teammate write landing between the check and the sync is left for the same-size pass right after
    # (which classifies it) or the next pull, instead of overwriting a local edit with no snapshot and no report.
    # Not with --delete (deletes are not in the include list); a root with too many planned files is reported WIDE.
    if [[ -z "$DELETE" ]]; then
      _pf=()
      for root in "${SYNC_ROOTS[@]}"; do _pf+=( --root "$root" ); done
      if python3 "$GUARD_PY" plan-filter "${_guard_common[@]}" --plan-log "$_plan" "${_pf[@]}" --out-dir "$GUARD_TMP" \
           > "$GUARD_TMP/pf.out" 2> "$GUARD_TMP/pf.err"; then
        while IFS=$'\t' read -r _k _a _b; do
          [[ "$_k" == WIDE ]] && echo "    ⚠️  $_a: $_b planned downloads — too many to pin; this root keeps the check-to-sync window"
        done < "$GUARD_TMP/pf.out"
      else
        echo "⚠️  guard: could not pin the downloads to the checked plan (the check-to-sync window stays open):" >&2
        tail -2 "$GUARD_TMP/pf.err" | sed 's/^/   /' >&2
      fi
    fi
  fi
  [[ "$SNAPSHOT" -eq 1 ]] || SNAP=""
  if [[ -n "$SNAP" ]]; then
  # ⚠️ mkdir the snapshot root BEFORE writing the list. The first version of this guard
  # redirected into "$SNAP.list" while $SNAP did not exist yet: the redirect failed, the
  # loop produced nothing, and it printed "nothing existing would be replaced" while the
  # pull went on to destroy the canary file. A guard that cannot fire is worse than none.
  mkdir -p "$SNAP"
  : > "$SNAP.list"
  _n=0
  while IFS= read -r _rel; do
    [[ -n "$_rel" ]] || continue
    # Built from the S3 key, not from aws's printed destination: that is relative to this
    # script's directory ("../STATUS.md"), which needed path resolution and broke on spaces.
    _dst="$LOCAL_DATA/$_rel"
    [[ -f "$_dst" ]] || continue                        # new file: nothing to lose
    if [[ -s "$GUARD_TMP/held.list" ]] && grep -Fxq -- "$_rel" "$GUARD_TMP/held.list"; then continue; fi   # kept by the guard
    mkdir -p "$SNAP/$(dirname "$_rel")" 2>/dev/null || continue
    cp -p "$_dst" "$SNAP/$_rel" 2>/dev/null || continue
    _n=$((_n+1)); echo "$_rel" >> "$SNAP.list"
  done < <(_planned_rels "$_plan")

  if [[ "$_n" -gt 0 ]]; then
    echo "    ⚠️  $_n existing local file(s) will be REPLACED. Snapshot: $SNAP"
    head -25 "$SNAP.list" | sed 's/^/       /'
    [[ "$_n" -gt 25 ]] && echo "       ... and $((_n-25)) more (full list: $SNAP.list)"
    echo "    Undo the whole pull with:  cp -a \"$SNAP/.\" \"$LOCAL_DATA/\""
  else
    echo "    nothing existing would be replaced."
    rmdir "$SNAP" 2>/dev/null || true; rm -f "$SNAP.list" 2>/dev/null || true   # a non-empty SNAP (deleted/ from the step above, same second) must not abort the pull
  fi
  fi   # snapshot

  # Case-colliding keys: two S3 objects differing only in case map to ONE file on a
  # case-insensitive filesystem (APFS, the WSL/NTFS mount), so every pull picks a winner
  # at random. This destroyed a teammate's ticket doc on 2026-09-17.
  # Whole relative path, lower-cased (the old `cut -d' ' -f1` would have flagged "a b.docx" and
  # "a c.docx" as a collision once names with spaces reached this check).
  _dupes="$(_planned_rels "$_plan" | awk '{print tolower($0)}' | sort | uniq -d)"
  if [[ -n "$_dupes" ]]; then
    echo "" >&2
    echo "⛔ CASE-COLLIDING FILES — two bucket objects differ only in capitalisation and map" >&2
    echo "   to ONE local file here. The pull would pick a winner at random:" >&2
    sed 's/^/     /' <<<"$_dupes" >&2
    echo "   Delete the wrong-cased key in the bucket first. Canonical: lowercase sst-NNNN.md" >&2
    exit 3
  fi
fi

# Per-root sync (2026-09-04). aws s3 sync stats the WHOLE source tree before applying
# any --exclude, so pointing it at data/ pays for 20k node_modules files it will never
# upload. Walking only the roots in scope keeps purely-local trees free. JUNK_ARGS still
# runs last as the backstop for junk that lives INSIDE a synced root.
for root in "${SYNC_ROOTS[@]}"; do
  fvar="FILTERS_${root//-/_}"
  # `declare -n` (nameref) is bash 4.3+. Stock macOS ships bash 3.2, where it is an
  # "invalid option" and the sync dies on the first root -- after validate.sh has
  # already printed MACHINE READY. Expand the named array indirectly instead. The
  # ${a[@]+"${a[@]}"} guard is needed because most FILTERS_* are EMPTY arrays and
  # `set -u` treats "${empty[@]}" as unbound on bash < 4.4.
  filters=()
  eval "filters=( \${$fvar[@]+\"\${$fvar[@]}\"} )"

  # ⚠️ Never pull back THIS machine's own activity ledger. The bucket copy is uploaded
  # DURING a push, before that run appends its own record at exit, so it is always one
  # record behind local — and `aws s3 sync` transfers on a size difference, so a later
  # pull silently ROLLS THE AUDIT TRAIL BACK. Observed 2026-09-17: the 06:05Z push
  # record vanished and activity.sh then reported "last push FAILED" for a push that had
  # succeeded. A ledger that can lose entries is worse than none, because it is believed.
  # Other machines' ledgers are pulled normally — only our own is authoritative locally.
  pull_only=()
  if [[ "$root" == "changes" && -n "${MACHINE_NAME:-}" ]]; then
    pull_only=( --exclude "s3-sync/_activity/${MACHINE_NAME}.jsonl" )
  fi

  echo ">>> $root"
  DEL_EXCL=()
  if [[ $DEL_OK -eq 1 ]]; then
    deletions_exclude_args "$root" pull || {
      echo "⛔ deletion excludes for $root failed — aborting pull." >&2
      exit 1
    }
  fi
  GX=()   # guard v2: files kept local (see the pre-pull check)
  if [[ -f "$GUARD_TMP/excl.$root" ]]; then
    while IFS= read -r _p; do [[ -n "$_p" ]] && GX+=( --exclude "$_p" ); done < "$GUARD_TMP/excl.$root"
  fi
  GI=()   # guard v2: download only the files the pre-pull check classified (an empty list = nothing to download)
  if [[ -z "$DRYRUN" && -f "$GUARD_TMP/incl.$root" ]]; then
    GI=( --exclude "*" )
    while IFS= read -r _p; do [[ -n "$_p" ]] && GI+=( --include "$_p" ); done < "$GUARD_TMP/incl.$root"
  fi
  aws s3 sync "s3://$BUCKET/$PREFIX/$root" "$LOCAL_DATA/$root" \
    --profile "$READ_PROFILE" --region "$REGION" \
    ${filters[@]+"${filters[@]}"} "${JUNK_ARGS[@]}" "${LOCAL_ONLY_ARGS[@]}" \
    ${pull_only[@]+"${pull_only[@]}"} ${DEL_EXCL[@]+"${DEL_EXCL[@]}"} ${GI[@]+"${GI[@]}"} ${GX[@]+"${GX[@]}"} \
    $DELETE $DRYRUN | tee -a "$ACTLOG" "$GUARD_TMP/sync.$root"
  # ── Same-size updates (guard v2, 2026-11-26) ──
  # `aws s3 sync` downloads only on a size difference or a NEWER local mtime, so a teammate's same-size edit
  # (a status word, a digit — one ticket key changed to another in STATUS.md, measured 11-26) never arrives, and the pull exits 0.
  # After the sync, ask the guard which bucket-changed keys still differ from a copy we never touched, and fetch
  # them one by one. Edited-here copies are never fetched: a two-sided same-size edit is reported as a conflict.
  if [[ $GUARD_ON -eq 1 ]]; then
    _px=( --root "$root" --skip-keys "$GUARD_TMP/held.list" )
    [[ -n "$DRYRUN" ]] && _px+=( --skip-log "$GUARD_TMP/sync.$root" )
    [[ -z "$DRYRUN" ]] && _px+=( --write )
    python3 "$GUARD_PY" pull-extra "${_guard_common[@]}" "${_px[@]}" -- \
      ${filters[@]+"${filters[@]}"} "${JUNK_ARGS[@]}" "${LOCAL_ONLY_ARGS[@]}" \
      ${pull_only[@]+"${pull_only[@]}"} ${DEL_EXCL[@]+"${DEL_EXCL[@]}"} ${GX[@]+"${GX[@]}"} \
      > "$GUARD_TMP/extra.$root" 2> "$GUARD_TMP/extra.err" \
      || { echo "⚠️  guard: same-size check failed for $root:" >&2; tail -2 "$GUARD_TMP/extra.err" | sed 's/^/   /' >&2; }
    : > "$GUARD_TMP/fetched.$root"
    while IFS=$'\t' read -r _k _a _b _c; do
      case "$_k" in
        FETCH)
          if [[ -n "$DRYRUN" ]]; then
            echo "(dryrun) same-size update, would fetch: $_a"
          else
            if [[ -n "$SNAP" ]]; then mkdir -p "$SNAP/$(dirname "$_a")" && cp -p "$LOCAL_DATA/$_a" "$SNAP/$_a" 2>/dev/null || true; fi
            if aws s3 cp "s3://$BUCKET/$PREFIX/$_a" "$LOCAL_DATA/$_a" --profile "$READ_PROFILE" --region "$REGION" --only-show-errors; then
              echo "download: s3://$BUCKET/$PREFIX/$_a to $LOCAL_DATA/$_a" | tee -a "$ACTLOG" "$GUARD_TMP/fetched.$root"
              echo "    ^ same-size update the sync could not see"
            else
              echo "⚠️  could not fetch same-size update $_a" >&2
            fi
          fi
          ;;
        CONFLICT) GUARD_CONFLICTS+=( "$_a  (same size; $_c)" ) ;;
      esac
    done < "$GUARD_TMP/extra.$root"
    if [[ -s "$GUARD_TMP/fetched.$root" ]]; then
      python3 "$GUARD_PY" record "${_guard_common[@]}" --log "$GUARD_TMP/fetched.$root" --dir pull >/dev/null \
        || echo "⚠️  guard: could not record the same-size fetches of $root" >&2
    fi
  fi
  unset filters pull_only
done

if [[ $GUARD_ON -eq 1 ]]; then
  if [[ -z "$DRYRUN" ]]; then
    # What we just downloaded is now this machine's base for those keys.
    python3 "$GUARD_PY" record "${_guard_common[@]}" --log "$ACTLOG" --dir pull >/dev/null \
      || echo "⚠️  guard: could not record what this pull downloaded" >&2
  else
    # A dry run cannot exclude anything, so classify its plan afterwards and say what a real pull would do.
    echo ">>> overwrite guard (dry run): of the downloads above, a real pull would keep these local copies"
    _guard_pull "$ACTLOG" log || echo ">>> ⚠️  overwrite guard failed — a real pull would refuse (exit 4)." >&2
    [[ $GUARD_KEPT -eq 0 && ${#GUARD_CONFLICTS[@]} -eq 0 ]] && echo "    none"
  fi
  [[ $GUARD_KEPT -gt 0 ]] && echo ">>> $GUARD_KEPT file(s) edited here were not replaced by older bucket copies — push them when ready."
elif [[ "$ALLOW_CLOBBER" -eq 1 ]]; then
  echo ">>> overwrite guard: DISABLED by --allow-clobber (local edits were replaced; see the snapshot)."
  # Still record what was downloaded (review 2026-11-27): taking theirs wholesale makes the bucket's copy the one we
  # saw, so a conflict recorded by an earlier pull does not keep refusing the next push.
  if [[ -z "$DRYRUN" && $GUARD_AVAIL -eq 1 ]]; then
    python3 "$GUARD_PY" record "${_guard_common[@]}" --log "$ACTLOG" --dir pull >/dev/null \
      || echo "⚠️  guard: could not record what this pull downloaded" >&2
  fi
fi

# After the sync: a consumed/ twin that just arrived retires the local copy (_queue_reconcile.sh).
declare -f reconcile_refresh_queue >/dev/null 2>&1 && reconcile_refresh_queue "$DRYRUN"

# The client-name list is common (2026-10-31): rebuild the local .sanitise-names from the
# synced one-file-per-addition folder, so every machine checks against the same list.
# Missing folder = warning only — the pull itself succeeded.
if [[ -z "$DRYRUN" ]]; then
  # S3 keeps no file modes: a pulled script lands without its execute bit (measured 2026-11-02
  # on macOS — ./data-push.sh failed after the pull). Restore it on every pull.
  for _sh in "$LOCAL_DATA"/changes/s3-sync/*.sh "$LOCAL_DATA"/knowledge-graph/*.sh; do
    if [[ -f "$_sh" && ! -x "$_sh" ]]; then chmod +x "$_sh" 2>/dev/null || true; fi
  done
  _kc="$LOCAL_DATA/changes/tools/knowledge_capture/knowledge_capture.py"
  if [[ -r "$_kc" ]] && command -v python3 >/dev/null 2>&1; then
    python3 "$_kc" names-rebuild "$LOCAL_DATA/changes/sanitise-names.d" "$LOCAL_DATA/../.sanitise-names" || true
  else
    echo "⚠️  client-name list not rebuilt (knowledge_capture.py or python3 missing)" >&2
  fi
fi
if [[ ${#GUARD_CONFLICTS[@]} -gt 0 ]]; then
  _guard_conflict_report
  if [[ -z "$DRYRUN" ]]; then
    _act_status="conflict"   # not "ok": a pull that left conflicts must not count as having seen the bucket
    exit 6
  fi
fi
_act_status="ok"
