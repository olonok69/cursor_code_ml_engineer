# Deletion list helper — sourced by data-pull.sh, data-push.sh and delete.sh.
#
# The list lives at s3://$BUCKET/$PREFIX/_deletions.jsonl, OUTSIDE every synced root (like _publisher.json), and is
# touched only by direct s3api calls. Inside a synced root, the first contributor push would replace it with a stale
# copy. Only delete.sh (publisher + baton) writes it; entries are appended, never edited.
# Design: README.md, point 6 ("Deleted on purpose")
#
# ⚠️ Reading follows the baton rule (publisher.sh fetch, 2026-09-08): a 404 means "no deletions yet"; ANY other
# failure is "unreadable" and must never be treated as an empty list.
# bash 3.2 safe (stock macOS): no namerefs, no mapfile.

DELETIONS_KEY="$PREFIX/_deletions.jsonl"
DELETIONS_FILE=""
DELETIONS_ETAG=""
DEL_EXCL=()
DEL_MOVED=0
DEL_KEPT=0

deletions_fetch() {
  local prof="${1:-${READ_PROFILE:-$PROFILE}}" out rc
  DELETIONS_FILE="$(mktemp)"
  out="$(aws s3api get-object --bucket "$BUCKET" --key "$DELETIONS_KEY" "$DELETIONS_FILE" \
         --profile "$prof" --region "$REGION" --query ETag --output text 2>&1)" && rc=0 || rc=$?
  if [[ $rc -eq 0 ]]; then DELETIONS_ETAG="$out"; return 0; fi
  # Only S3's own "no such key" answers count as absent. NOT a bare "does not exist" / "Not Found": botocore says
  # "Token for <session> does not exist" after `aws sso logout`, which would read an unreadable list as empty.
  if grep -qE '(NoSuchKey)|(An error occurred \(404\))' <<<"$out"; then
    : > "$DELETIONS_FILE"; DELETIONS_ETAG=""; return 0
  fi
  echo "⛔ could not read the deletion list s3://$BUCKET/$DELETIONS_KEY — this is NOT 'no deletions':" >&2
  printf '%s\n' "$out" | tail -2 | sed 's/^/   /' >&2
  echo "   If the token expired: aws sso logout && aws sso login" >&2
  return 1
}

deletions_py() {
  python3 - "$DELETIONS_FILE" "$@" <<'PY'
import json, re, sys
path, cmd, args = sys.argv[1], sys.argv[2], sys.argv[3:]
latest = {}
try:
    for n, line in enumerate(open(path, encoding="utf-8"), 1):
        if line.strip():
            e = json.loads(line)
            latest[e["path"]] = e
except (ValueError, KeyError) as exc:
    sys.stderr.write(f"deletion list line {n} is corrupt: {exc}\n"); sys.exit(3)
tomb = sorted(p for p, e in latest.items() if e.get("op") == "delete")
esc = lambda s: re.sub(r"([\[\]*?])", lambda m: "[" + m.group(1) + "]", s)
if cmd == "tombstoned":
    print("\n".join(tomb)) if tomb else None
elif cmd == "excludes":
    # excludes <root> [local <dir> | keys <file>]: with a source side given, keep only the deleted paths that EXIST
    # there — an exclude for a path absent from the side being copied from does nothing, but every --exclude costs
    # the CLI a pattern match per file (2,470 patterns = ~36 ms/file, measured 2026-11-12).
    # ⚠️ Do NOT fall back to the full tombstone list if the source side cannot be read. On Windows/Git Bash that
    # list is ~2,500 --exclude args and aws dies with "Argument list too long" (exit 126). Fail closed instead.
    # An empty keys file is a successful listing of zero objects, not an error.
    import os
    pre = args[0].rstrip("/") + "/"
    rels = [p[len(pre):] for p in tomb if p.startswith(pre)]
    if len(args) >= 3:
        mode, src = args[1], args[2]
        try:
            if mode == "local":
                if not os.path.isdir(src):
                    raise OSError(f"no local dir {src}")
                rels = [r for r in rels if os.path.lexists(os.path.join(src, r))]
            elif mode == "keys":
                keys = set(open(src, encoding="utf-8").read().splitlines())
                rels = [r for r in rels if r in keys]
            else:
                raise ValueError(f"unknown exclude mode {mode}")
        except (OSError, ValueError) as exc:
            sys.stderr.write(f"⛔ exclude filter unavailable ({exc}) — refusing the full tombstone list\n")
            sys.exit(1)
    out = [esc(r) for r in rels]
    print("\n".join(out)) if out else None
elif cmd == "field":
    v = latest.get(args[0], {}).get(args[1])
    print("" if v is None else v)
elif cmd == "append":
    json.loads(args[0])  # refuse to append something that is not JSON
    sys.stdout.write(open(path, encoding="utf-8").read().rstrip("\n") + ("\n" if latest else "") + args[0] + "\n")
else:
    sys.exit(2)
PY
}

# Relative keys under $PREFIX/<root>/ in the bucket, one per line, cached per run next to the deletion list (the pull
# asks twice per root: snapshot dry-run + real sync). Prints the cache path; returns 1 if the listing failed.
# Paginate page-by-page. A single `list-objects-v2 --query Contents[].Key --output json` over a large prefix is
# swallowed (`2>/dev/null`) and, on CLI pagination, is not always one JSON value — python then fails, we used to
# fall back to every tombstone as --exclude, and Windows/Git Bash died with argv too long (measured 2026-11-13:
# 2,472 excludes, 0 of them still in the bucket). An empty cache file means "listed, zero keys", not "not listed".
_del_bucket_keys() {
  local root="$1" cache="${DELETIONS_FILE}.keys.${1//\//_}"
  if [[ -f "$cache" ]]; then
    printf '%s\n' "$cache"
    return 0
  fi
  local pre="$PREFIX/$root/" token="" page err rc
  : > "$cache"
  while true; do
    page="$(mktemp)"; err="$(mktemp)"
    extra=()
    [[ -n "$token" ]] && extra=( --continuation-token "$token" )
    # Windows aws.exe encodes JSON as the console code page (cp1252). Keys with U+202F etc.
    # then raise charmap UnicodeEncodeError (rc=255) and used to look like a listing failure.
    PYTHONUTF8=1 PYTHONIOENCODING=utf-8 aws s3api list-objects-v2 --bucket "$BUCKET" --prefix "$pre" \
      --profile "${READ_PROFILE:-$PROFILE}" --region "$REGION" \
      --max-keys 1000 --output json --no-paginate \
      ${extra[@]+"${extra[@]}"} > "$page" 2> "$err" && rc=0 || rc=$?
    if [[ $rc -ne 0 ]]; then
      echo "⛔ could not list s3://$BUCKET/$pre (rc=$rc):" >&2
      tail -2 "$err" | sed 's/^/   /' >&2
      rm -f "$cache" "$page" "$err"
      return 1
    fi
    token="$(python3 - "$page" "$pre" "$cache" <<'PY'
import json, sys
page, pre, cache = sys.argv[1], sys.argv[2], sys.argv[3]
d = json.load(open(page, encoding="utf-8"))
with open(cache, "a", encoding="utf-8") as out:
    for o in d.get("Contents") or []:
        k = o.get("Key") or ""
        if k.startswith(pre):
            out.write(k[len(pre):] + "\n")
sys.stdout.write(d.get("NextContinuationToken") or "")
PY
)" || { rm -f "$cache" "$page" "$err"; echo "⛔ could not parse listing for s3://$BUCKET/$pre" >&2; return 1; }
    rm -f "$page" "$err"
    [[ -n "$token" ]] || break
  done
  printf '%s\n' "$cache"
}

# Windows/Git Bash CreateProcess is ~8–32 KiB. 2,472 --exclude args do not fit. Linux/mac ARG_MAX is larger; still
# refuse a full-tombstone argv rather than wait for aws to die with "Argument list too long".
_del_excl_argv_cap() {
  case "$(uname -s 2>/dev/null)" in
    MINGW*|MSYS*|CYGWIN*) echo 6000 ;;
    *) echo 400000 ;;
  esac
}

# deletions_exclude_args <root> [push|pull]
# With a direction, excludes only the deleted paths present on the side being copied from (local for push, bucket for
# pull). Without one — or with --delete, where an exclude also shields the DESTINATION — the full list, as before.
# Returns 1 if the source side cannot be listed/read, or if the argv would be too long. Callers must abort.
deletions_exclude_args() {
  DEL_EXCL=()
  local root="$1" side="${2:-}" mode="" src="" x rc
  if [[ -z "${DELETE:-}" ]]; then
    case "$side" in
      push) mode=local; src="$LOCAL_DATA/$root" ;;
      pull)
        src="$(_del_bucket_keys "$root")" && rc=0 || rc=$?
        if [[ $rc -ne 0 || -z "$src" ]]; then
          echo "⛔ cannot list s3://$BUCKET/$PREFIX/$root/ — not passing every tombstone as --exclude." >&2
          return 1
        fi
        mode=keys
        ;;
    esac
  fi
  local excl_out excl_err
  excl_out="$(mktemp)"; excl_err="$(mktemp)"
  if [[ -n "$mode" ]]; then
    deletions_py excludes "$root" "$mode" "$src" > "$excl_out" 2> "$excl_err" && rc=0 || rc=$?
  else
    deletions_py excludes "$root" > "$excl_out" 2> "$excl_err" && rc=0 || rc=$?
  fi
  if [[ $rc -ne 0 ]]; then
    cat "$excl_err" >&2
    rm -f "$excl_out" "$excl_err"
    return 1
  fi
  while IFS= read -r x; do
    [[ -n "$x" ]] && DEL_EXCL+=( --exclude "$x" )
  done < "$excl_out"
  rm -f "$excl_out" "$excl_err"
  local bytes=0
  for x in "${DEL_EXCL[@]+"${DEL_EXCL[@]}"}"; do
    bytes=$((bytes + ${#x} + 1))
  done
  local cap; cap="$(_del_excl_argv_cap)"
  if [[ $bytes -gt $cap ]]; then
    echo "⛔ deletion excludes for $root are ${#DEL_EXCL[@]} args / ${bytes} bytes (cap ${cap} on $(uname -s))." >&2
    echo "   aws would die with Argument list too long. Fix the listing; do not pass the full tombstone list." >&2
    DEL_EXCL=()
    return 1
  fi
  return 0
}

_del_md5() {
  if command -v md5sum >/dev/null 2>&1; then md5sum "$1" 2>/dev/null | awk '{print $1}'
  elif command -v md5 >/dev/null 2>&1; then md5 -q "$1" 2>/dev/null
  else python3 -c "import hashlib,sys;print(hashlib.md5(open(sys.argv[1],'rb').read()).hexdigest())" "$1"
  fi
}
_del_size() { python3 -c "import os,sys;print(os.path.getsize(sys.argv[1]))" "$1"; }

deletions_apply_local() {
  local data="$1" snap="$2" mode="$3" p f want_md5 want_size reason
  DEL_MOVED=0; DEL_KEPT=0
  local moved_list="" kept_list=""
  while IFS= read -r p; do
    [[ -n "$p" ]] || continue
    f="$data/$p"
    [[ -f "$f" ]] || continue
    want_md5="$(deletions_py field "$p" md5)"; want_size="$(deletions_py field "$p" size)"
    reason="$(deletions_py field "$p" reason)"
    if { [[ -n "$want_md5" ]] && [[ "$(_del_md5 "$f")" == "$want_md5" ]]; } ||
       { [[ -z "$want_md5" && -n "$want_size" ]] && [[ "$(_del_size "$f")" == "$want_size" ]]; }; then
      if [[ "$mode" == "go" ]]; then
        mkdir -p "$snap/deleted/$(dirname "$p")" && mv "$f" "$snap/deleted/$p"
      fi
      DEL_MOVED=$((DEL_MOVED+1)); moved_list+="       $p — $reason"$'\n'
    elif [[ -z "$want_md5" && -z "$want_size" ]]; then
      # Recorded with no checksum (the file was already gone when it was recorded). "Differs" would be false and
      # reads as "you edited it" (2026-10-12): say what is actually known.
      DEL_KEPT=$((DEL_KEPT+1))
      kept_list+="    ⚠️  $p was deleted upstream; no checksum was recorded, so this copy cannot be matched — kept. If you never edited it, delete it yourself."$'\n'
    else
      DEL_KEPT=$((DEL_KEPT+1))
      kept_list+="    ⚠️  $p was deleted upstream but your copy differs — kept. Ask the publisher, or delete it yourself."$'\n'
    fi
  done < <(deletions_py tombstoned)
  if [[ $DEL_MOVED -gt 0 ]]; then
    if [[ "$mode" == "go" ]]; then
      echo ">>> $DEL_MOVED file(s) deleted upstream (moved to $snap/deleted/):"
    else
      echo ">>> $DEL_MOVED file(s) deleted upstream (a real pull would move them aside):"
    fi
    printf '%s' "$moved_list"
  fi
  [[ $DEL_KEPT -gt 0 ]] && printf '%s' "$kept_list"
  return 0
}
