#!/usr/bin/env python3
"""Shared-record overwrite guard for data-push.sh / data-pull.sh (guard v2, 2026-11-26).

`aws s3 sync` is last-writer-wins: a push uploads any file whose size differs (or whose local mtime is newer), and a
pull downloads any file whose size differs — neither looks at who changed what since we last synced. That reverted
teammates' ticket docs three times in one week (a teammate's incident review, 2026-11-25). The hub guard
(data-push.sh, exit 4) covered only a handful of hub files.

This helper classifies, per key, whether the BUCKET copy changed since this machine last saw it, and whether the LOCAL
copy did:

                       bucket unchanged          bucket changed
    local unchanged    sync as today             push: STALE  -> skip it (our copy is old), report
                                                 pull: download as today
    local changed      push: upload as today     push: CONFLICT -> refuse (exit 4) unless --allow-clobber
                       pull: KEEP local, report  pull: CONFLICT -> keep local, report, exit 6

"Changed since we last saw it" is decided per key by a local base record (the md5 of the version we last transferred
or held — `.guard-seen/<machine>.tsv`, never synced) and, for keys with no base yet, by `since` = the START of this
machine's last successful --go pull (ledger `start` field; legacy entries without one: `ts` minus a margin).
Identical content (local md5 == ETag) is never a collision.

Subcommands (all print TAB-separated lines; bash glue in data-push.sh / data-pull.sh):
  push     --root R ...            classify the keys of one root before a push
  pull     --plan-rels F ...       classify the downloads a pull plans over existing local files
  record   --log F --dir push|pull record what a real sync transferred as the new base
  resolve  --key root/rel ...      after a manual merge: mark the bucket's current copy as seen
  since    --root R ...            print the since used for a root (debugging)
  plan-filter --plan-log F --root R ...  per-root include lists: the real pull downloads only the files checked

Python 3.6+ (stock macOS python3 is 3.9; checked at start-up). The ISO parser is hand-written, because the stdlib one needs 3.7. No third-party
imports. Never imports boto: talks to `aws` like the scripts.
"""
import argparse
import datetime
import fnmatch
import hashlib
import json
import os
import re
import subprocess
import sys
import tempfile

if sys.version_info < (3, 6):
    sys.stderr.write("_sync_guard.py needs Python 3.6 or newer (found %d.%d)\n" % sys.version_info[:2])
    sys.exit(3)

MULTIPART_MIN = 8 * 1024 * 1024  # aws CLI default multipart_threshold: at/above this the ETag is not the md5
# Clock-skew margin (seconds) taken off every `since`: a teammate write stamped by S3 up to this long BEFORE our last
# pull started still counts as unseen. Machine clocks and S3's clock disagree by seconds, not minutes; 120 s covers
# that with room, and an earlier since only ever flags more (conservative). Override: GUARD_SKEW_MARGIN in config.env.
SINCE_SKEW_MARGIN = int(os.environ.get("GUARD_SKEW_MARGIN", "120"))
# The real pull downloads only the files the guard checked (closes the check-to-sync window). Above this many planned
# files in one root (a first pull on a new machine) the include list is not used and that root keeps the window.
PLAN_INCLUDE_MAX = int(os.environ.get("GUARD_PLAN_INCLUDE_MAX", "2000"))
MP = "mp:"  # base-record prefix: the bucket's multipart ETag (comparable to the next listing; not a content md5)


# ── small helpers ────────────────────────────────────────────────────────────
ISO_RE = re.compile(r"^(\d{4})-(\d{2})-(\d{2})[T ](\d{2}):(\d{2}):(\d{2})(\.\d+)?(Z|[+-]\d{2}:?\d{2})?$")


def iso_to_epoch(s):
    """ISO 8601 as the CLI and the ledger write it -> epoch seconds (UTC when no offset). Python 3.6-safe."""
    m = ISO_RE.match((s or "").strip())
    if not m:
        return None
    y, mo, d, hh, mi, ss, frac, tz = m.groups()
    try:
        t = datetime.datetime(int(y), int(mo), int(d), int(hh), int(mi), int(ss), tzinfo=datetime.timezone.utc)
    except ValueError:
        return None
    e = t.timestamp() + (float(frac) if frac else 0.0)
    if tz and tz != "Z":
        sign = 1 if tz[0] == "+" else -1
        digits = tz[1:].replace(":", "")
        e -= sign * (int(digits[:2]) * 3600 + int(digits[2:]) * 60)
    return e


def epoch_to_iso(t):
    if t is None:
        return "none"
    return datetime.datetime.fromtimestamp(t, datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def md5_of(path):
    h = hashlib.md5()
    with open(path, "rb") as fh:
        for chunk in iter(lambda: fh.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()


def esc_pattern(rel):
    """aws --exclude uses fnmatch: make every char literal (same rule as _deletions.sh)."""
    return re.sub(r"([\[\]*?])", lambda m: "[" + m.group(1) + "]", rel)


def out(*fields):
    sys.stdout.write("\t".join(str(f) for f in fields) + "\n")


def parse_filters(args):
    """[--exclude P | --include P]... -> [(include?, P)]. Mirrors aws: last matching rule wins, default include."""
    rules, i = [], 0
    while i < len(args):
        a = args[i]
        if a in ("--exclude", "--include") and i + 1 < len(args):
            rules.append((a == "--include", args[i + 1]))
            i += 2
        else:
            i += 1  # --delete / --dryrun etc. are not filters
    return rules


def included(rel, rules):
    ok = True
    for inc, pat in rules:
        if fnmatch.fnmatchcase(rel, pat):
            ok = inc
    return ok


# ── ledger: since ────────────────────────────────────────────────────────────
def since_for(ledger, root, ops, margin):
    """START of the last successful --go sync of an allowed op that covered `root`.

    Entries written before guard v2 have no `start`: use ts - margin (conservative: an earlier since flags more).
    An entry with a `roots` list covers only those roots; without one it covered every root."""
    best = None
    if not ledger or not os.path.isfile(ledger):
        return None
    with open(ledger, encoding="utf-8") as fh:
        for line in fh:
            line = line.strip()
            if not line:
                continue
            try:
                r = json.loads(line)
            except ValueError:
                continue
            if r.get("mode") != "go" or r.get("status") != "ok" or r.get("op") not in ops:
                continue
            roots = r.get("roots")
            if roots and root not in roots:
                continue
            t = iso_to_epoch(r.get("start") or "")
            if t is None:
                t = iso_to_epoch(r.get("ts") or "")
                if t is None:
                    continue
                t -= margin
            if best is None or t > best:
                best = t
    return None if best is None else best - SINCE_SKEW_MARGIN


# ── base manifest (local only) ───────────────────────────────────────────────
def load_manifest(path):
    m = {}
    if path and os.path.isfile(path):
        with open(path, encoding="utf-8") as fh:
            for line in fh:
                p = line.rstrip("\n").split("\t")
                if len(p) >= 3:
                    # key -> (md5 | "conflict" | "mp:<etag>" | legacy "multipart", size, recorded-at epoch or None)
                    m[p[0]] = (p[1], p[2], iso_to_epoch(p[3]) if len(p) >= 4 else None)
    return m


def save_manifest(path, m, updates):
    if not updates:
        return
    m.update(updates)
    d = os.path.dirname(path) or "."
    os.makedirs(d, exist_ok=True)
    fd, tmp = tempfile.mkstemp(dir=d, prefix=".tmp-")
    now = datetime.datetime.now(datetime.timezone.utc).timestamp()
    with os.fdopen(fd, "w", encoding="utf-8") as fh:
        for k in sorted(m):
            v = m[k]
            # Rows touched by this run get the current time; the others keep theirs (it dates the record, and
            # an "mp:" record judges local edits by it).
            t = now if k in updates or len(v) < 3 or v[2] is None else v[2]
            fh.write("%s\t%s\t%s\t%s\n" % (k, v[0], v[1], epoch_to_iso(t)))
    os.replace(tmp, path)


def base_of_local(path):
    return (md5_of(path), str(os.path.getsize(path)))


def bucket_matches(etag, size, base):
    """Is the bucket object (etag,size) the version recorded in base (md5,size)?"""
    md5, bsize = base[0], base[1]
    if md5 == "conflict":
        return False
    if md5.startswith(MP):
        return etag == md5[len(MP):]   # recorded multipart ETag: exact comparison
    if "-" not in etag:
        return etag == md5
    return str(size) == str(bsize)  # content md5 recorded, multipart ETag listed: size is the only cheap signal


def bucket_identity(etag):
    """What to record as 'the bucket version we saw': the md5 (single-part ETag) or the multipart ETag itself."""
    return etag if "-" not in etag else MP + etag


# ── bucket listing ───────────────────────────────────────────────────────────
LIST_QUERY = "Contents[].[Key,LastModified,ETag,Size]"


def list_root(a, root):
    """{rel: (lastmodified_epoch, etag, size)} for every key under PREFIX/root/.

    With --cache FILE (bash passes it when more than one root is in scope) the WHOLE prefix is listed once per run
    and every root is sliced from it: 14.1k keys in 6 s, against ~2 s per root for 16 separate listings (36 s)."""
    cache = getattr(a, "cache", "")
    if cache:
        if not os.path.isfile(cache):
            whole = list_prefix(a, "%s/" % a.prefix)
            tmp = cache + ".tmp"
            with open(tmp, "w", encoding="utf-8") as fh:
                json.dump(whole, fh)
            os.replace(tmp, cache)
        with open(cache, encoding="utf-8") as fh:
            whole = json.load(fh)
        pre = root + "/"
        return {k[len(pre):]: tuple(v) for k, v in whole.items() if k.startswith(pre)}
    return list_prefix(a, "%s/%s/" % (a.prefix, root))


def list_prefix(a, pre):
    """{key relative to pre: (lastmodified_epoch, etag, size)}.

    First one auto-paginated CLI call (6 s for the 11.4k keys of changes/, measured 2026-11-26), because each extra
    `aws` process costs ~2 s of start-up: the page-by-page loop below took 24 s for the same listing. If that output
    does not parse as one JSON list (the 2026-11-13 _deletions.sh failure mode), fall back to page-by-page."""
    env = dict(os.environ, PYTHONUTF8="1", PYTHONIOENCODING="utf-8")
    p = subprocess.run(["aws", "s3api", "list-objects-v2", "--bucket", a.bucket, "--prefix", pre,
                        "--profile", a.profile, "--region", a.region, "--page-size", "1000",
                        "--output", "json", "--query", LIST_QUERY],
                       stdout=subprocess.PIPE, stderr=subprocess.PIPE, env=env)
    if p.returncode == 0:
        try:
            rows = json.loads(p.stdout.decode("utf-8") or "null")
            if rows is None:
                rows = []  # no keys under the prefix
            if isinstance(rows, list):
                res = {}
                for k, lm, etag, size in rows:
                    if k.startswith(pre):
                        res[k[len(pre):]] = (iso_to_epoch(lm or ""), (etag or "").strip('"'), int(size or 0))
                return res
        except (ValueError, TypeError):
            pass
    return list_prefix_paged(a, pre)


def list_prefix_paged(a, pre):
    res, token = {}, None
    env = dict(os.environ, PYTHONUTF8="1", PYTHONIOENCODING="utf-8")
    while True:
        cmd = ["aws", "s3api", "list-objects-v2", "--bucket", a.bucket, "--prefix", pre,
               "--profile", a.profile, "--region", a.region, "--max-keys", "1000",
               "--output", "json", "--no-paginate"]
        if token:
            cmd += ["--continuation-token", token]
        p = subprocess.run(cmd, stdout=subprocess.PIPE, stderr=subprocess.PIPE, env=env)
        if p.returncode != 0:
            raise RuntimeError("could not list s3://%s/%s (rc=%d): %s" % (
                a.bucket, pre, p.returncode, p.stderr.decode("utf-8", "replace").strip()[-300:]))
        d = json.loads(p.stdout.decode("utf-8") or "{}")
        for o in d.get("Contents") or []:
            k = o.get("Key") or ""
            if not k.startswith(pre):
                continue
            t = iso_to_epoch(o.get("LastModified") or "")
            res[k[len(pre):]] = (t, (o.get("ETag") or "").strip('"'), int(o.get("Size") or 0))
        token = d.get("NextContinuationToken")
        if not token:
            break
    return res


# ── classification ───────────────────────────────────────────────────────────
def classify(rel_key, local, since, row, base):
    """Return (kind, detail). kind in SAME / NOCHANGE / STALE-or-KEEP-candidates via flags."""
    t, etag, size = row
    lsize = os.path.getsize(local)
    lmtime = os.path.getmtime(local)
    lmd5 = None
    if "-" not in etag and lsize == size:
        lmd5 = md5_of(local)
        if lmd5 == etag:
            return "SAME", (lmd5, str(lsize)), False, False
    elif "-" in etag and lsize == size and base is None:
        # multipart object, same size, nothing recorded: cannot prove a difference cheaply — treat as same (gap)
        return "SAME", None, False, False
    if base is not None:
        bucket_changed = not bucket_matches(etag, size, base)
    else:
        bucket_changed = since is None or (t is not None and t > since)
    if base is not None and (base[0].startswith(MP) or base[0] == "multipart"):
        # The record holds the bucket's multipart ETag, not a content md5, so it cannot say whether OUR copy changed.
        # Judge by the time the record was written: a local file not modified since is the version we last saw.
        bt = base[2] if len(base) > 2 else None
        local_changed = bt is None or lmtime > bt
    elif base is not None and base[0] != "conflict":
        if lmd5 is None:
            lmd5 = md5_of(local)
        local_changed = lmd5 != base[0]
    elif base is not None:  # unresolved conflict recorded by a pull
        local_changed = True
    else:
        local_changed = since is None or lmtime > since
    detail = "bucket %s, local %s, since %s" % (epoch_to_iso(t), epoch_to_iso(lmtime), epoch_to_iso(since))
    return detail, None, bucket_changed, local_changed


def common_args(ap):
    ap.add_argument("--bucket", required=True)
    ap.add_argument("--prefix", required=True)
    ap.add_argument("--profile", required=True)
    ap.add_argument("--region", required=True)
    ap.add_argument("--local", required=True, help="LOCAL_DATA")
    ap.add_argument("--ledger", default="")
    ap.add_argument("--manifest", required=True)
    ap.add_argument("--exempt", action="append", default=[], help="root/rel never classified (own ledger)")
    ap.add_argument("--write", action="store_true", help="persist base records (real runs only)")
    ap.add_argument("--ops", default=os.environ.get("GUARD_SINCE_OPS", "pull"))
    ap.add_argument("--margin", type=int, default=int(os.environ.get("GUARD_LEGACY_MARGIN", "3600")))
    ap.add_argument("--cache", default="", help="per-run whole-prefix listing cache (multi-root runs)")


def cmd_push(a, filt, mode="push"):
    """mode "push": STALE / CONFLICT before an upload.
    mode "pull-extra": run AFTER a root's pull sync. Reports what the size-based sync left behind:
      FETCH    bucket changed, ours untouched, content still differs -> a same-size update the CLI never downloads
               (it only downloads on a size difference or a NEWER local mtime). A teammate's 11-26 STATUS.md edit.
      CONFLICT bucket changed and ours edited, but the sync did not touch it (same size) -> merge, exit 6."""
    rules = parse_filters(filt)
    skip = set()
    if getattr(a, "skip_keys", "") and os.path.isfile(a.skip_keys):
        with open(a.skip_keys, encoding="utf-8") as fh:
            skip = set(l.rstrip("\n") for l in fh if l.strip())
    if getattr(a, "skip_log", "") and os.path.isfile(a.skip_log):
        with open(a.skip_log, encoding="utf-8", errors="replace") as fh:
            skip.update(planned_rels_from_log(fh.read(), a.bucket, a.prefix))
    ops = a.ops.split()
    since = since_for(a.ledger, a.root, ops, a.margin)
    out("SINCE", a.root, epoch_to_iso(since))
    try:
        listing = list_root(a, a.root)
    except Exception as exc:  # noqa: BLE001 — fail closed with a reason
        out("ERROR", a.root, str(exc).replace("\t", " ").replace("\n", " "))
        return 3
    man = load_manifest(a.manifest)
    updates = {}
    exempt = set(a.exempt)
    nosince = 0
    for rel in sorted(listing):
        key = "%s/%s" % (a.root, rel)
        row = listing[rel]
        base = man.get(key)
        # Cheap pre-filter FIRST: only keys the bucket may have changed need a stat or a hash. (Stat-ing all
        # 11.4k keys of changes/ cost 25 s on the WSL /mnt/d mount, measured 2026-11-26; this leaves a handful.)
        if base is None and since is not None and (row[0] is None or row[0] <= since):
            continue
        if base is not None and bucket_matches(row[1], row[2], base):
            continue
        if key in exempt or key in skip or not included(rel, rules):
            continue
        local = os.path.join(a.local, a.root, rel)
        if not os.path.isfile(local):
            continue
        if base is None and since is None:
            if mode == "pull-extra":
                continue  # first recorded pull: nothing to compare against, runs as today
            # never pulled: cannot tell ours from theirs. Same content is still fine.
            kind, rec, _, _ = classify(key, local, since, row, None)
            if kind == "SAME":
                continue
            nosince += 1
            out("CONFLICT", rel, esc_pattern(rel), "no recorded --go pull on this machine")
            continue
        detail, rec, bc, lc = classify(key, local, since, row, base)
        if detail == "SAME":
            if rec:
                updates[key] = rec
            continue
        if not bc:
            continue
        if mode == "pull-extra":
            if lc:
                out("CONFLICT", key, esc_pattern(rel), detail)
                updates[key] = ("conflict", str(row[2]))
            else:
                out("FETCH", key, esc_pattern(rel), detail)  # recorded after the fetch, via `record`
        elif lc:
            out("CONFLICT", rel, esc_pattern(rel), detail)
        else:
            out("STALE", rel, esc_pattern(rel), detail)
            updates[key] = base_of_local(local)  # the version we hold IS the one we last saw
    if a.write:
        save_manifest(a.manifest, man, updates)
    return 0


def planned_rels_from_log(text, bucket, prefix):
    """Same parse as data-pull.sh _planned_rels: '<root>/<rel>' for every download line (keys may contain ' to ')."""
    pre = "download: s3://%s/%s/" % (bucket, prefix)
    rels = []
    for line in text.replace("\r", "\n").split("\n"):
        i = line.find(pre)
        if i < 0:
            continue
        x = line[i + len(pre):]
        hit = ""
        p = x.find(" to ")
        while p >= 0:
            src, dst = x[:p], x[p + 4:]
            rel = src[src.find("/") + 1:]
            if len(dst) >= len(rel) and dst.endswith(rel):
                hit = src
            p = x.find(" to ", p + 1)
        if hit:
            rels.append(hit)
    return rels


def uploaded_rels_from_log(text, bucket, prefix):
    pre = " to s3://%s/%s/" % (bucket, prefix)
    rels = []
    for line in text.replace("\r", "\n").split("\n"):
        if "upload: " not in line:
            continue
        i = line.rfind(pre)
        if i >= 0:
            rels.append(line[i + len(pre):].rstrip())
    return rels


def cmd_pull(a):
    if a.plan_log:
        with open(a.plan_log, encoding="utf-8", errors="replace") as fh:
            rels = planned_rels_from_log(fh.read(), a.bucket, a.prefix)
    else:
        with open(a.plan_rels, encoding="utf-8") as fh:
            rels = [l.rstrip("\n") for l in fh if l.strip()]
    ops = a.ops.split()
    exempt = set(a.exempt)
    by_root = {}
    for k in rels:
        if k in exempt or "/" not in k:
            continue
        if os.path.isfile(os.path.join(a.local, k)):
            by_root.setdefault(k.split("/", 1)[0], []).append(k)
    man = load_manifest(a.manifest)
    updates = {}
    rc = 0
    for root in sorted(by_root):
        since = since_for(a.ledger, root, ops, a.margin)
        out("SINCE", root, epoch_to_iso(since))
        if since is None and not any(k in man for k in by_root[root]):
            out("NOSINCE", root, "no recorded --go pull: first pull runs as today (snapshot only)")
            continue
        try:
            listing = list_root(a, root)
        except Exception as exc:  # noqa: BLE001
            out("ERROR", root, str(exc).replace("\t", " ").replace("\n", " "))
            rc = 3
            continue
        for key in sorted(set(by_root[root])):
            rel = key.split("/", 1)[1]
            row = listing.get(rel)
            if row is None:
                continue
            local = os.path.join(a.local, key)
            detail, rec, bc, lc = classify(key, local, since, row, man.get(key))
            if detail == "SAME":
                continue
            if bc and lc:
                out("CONFLICT", key, esc_pattern(rel), detail)
                updates[key] = ("conflict", str(row[2]))
            elif lc:
                out("KEEP", key, esc_pattern(rel), detail)
                updates[key] = (bucket_identity(row[1]), str(row[2]))
    if a.write:
        save_manifest(a.manifest, man, updates)
    return rc


def cmd_record(a):
    with open(a.log, encoding="utf-8", errors="replace") as fh:
        text = fh.read()
    if a.dir == "pull":
        keys = planned_rels_from_log(text, a.bucket, a.prefix)
    else:
        keys = uploaded_rels_from_log(text, a.bucket, a.prefix)
    man = load_manifest(a.manifest)
    updates = {}
    for k in keys:
        p = os.path.join(a.local, k)
        if os.path.isfile(p):
            updates[k] = base_of_local(p)
    save_manifest(a.manifest, man, updates)
    out("RECORDED", len(updates))
    return 0


def cmd_resolve(a):
    man = load_manifest(a.manifest)
    updates = {}
    env = dict(os.environ, PYTHONUTF8="1", PYTHONIOENCODING="utf-8")
    for k in a.key:
        p = subprocess.run(["aws", "s3api", "head-object", "--bucket", a.bucket, "--key", "%s/%s" % (a.prefix, k),
                            "--profile", a.profile, "--region", a.region, "--output", "json"],
                           stdout=subprocess.PIPE, stderr=subprocess.PIPE, env=env)
        if p.returncode != 0:
            out("ERROR", k, "head-object failed: " + p.stderr.decode("utf-8", "replace").strip()[-200:])
            return 3
        d = json.loads(p.stdout.decode("utf-8"))
        etag = (d.get("ETag") or "").strip('"')
        updates[k] = (bucket_identity(etag), str(d.get("ContentLength") or 0))
        out("RESOLVED" if a.write else "WOULD-RESOLVE", k, etag)
    if a.write:  # a dry run records nothing: the real push must still see the refusal
        save_manifest(a.manifest, man, updates)
    return 0


def cmd_plan_filter(a):
    """Per-root include lists from the pull plan: the real sync then downloads only files the guard checked.

    A teammate write that lands between the check and the sync is not downloaded by this pull (the next pull, or the
    same-size pass right after, classifies it), so it can never overwrite a local edit unseen. A root with more than
    PLAN_INCLUDE_MAX planned files is reported WIDE and gets no list (the window stays open there; first pulls only)."""
    with open(a.plan_log, encoding="utf-8", errors="replace") as fh:
        rels = planned_rels_from_log(fh.read(), a.bucket, a.prefix)
    by_root = {r: [] for r in a.root}
    for k in rels:
        r, _, rel = k.partition("/")
        if r in by_root and rel:
            by_root[r].append(rel)
    for r, lst in by_root.items():
        if len(lst) > PLAN_INCLUDE_MAX:
            out("WIDE", r, len(lst))
            continue
        with open(os.path.join(a.out_dir, "incl." + r), "w", encoding="utf-8") as fh:
            for rel in sorted(set(lst)):
                fh.write(esc_pattern(rel) + "\n")
        out("INCLUDES", r, len(set(lst)))
    return 0


def main():
    argv = sys.argv[1:]
    filt = []
    if "--" in argv:
        i = argv.index("--")
        argv, filt = argv[:i], argv[i + 1:]
    ap = argparse.ArgumentParser(prog="_sync_guard.py")
    sub = ap.add_subparsers(dest="cmd")
    p = sub.add_parser("push"); common_args(p); p.add_argument("--root", required=True)
    p = sub.add_parser("pull-extra"); common_args(p); p.add_argument("--root", required=True)
    p.add_argument("--skip-keys", default="", help="root/rel per line already handled (kept/conflict)")
    p.add_argument("--skip-log", default="", help="dry-run sync log: keys the sync itself would download")
    p = sub.add_parser("pull"); common_args(p)
    p.add_argument("--plan-rels", default=""); p.add_argument("--plan-log", default="")
    p = sub.add_parser("record"); common_args(p)
    p.add_argument("--log", required=True); p.add_argument("--dir", choices=("push", "pull"), required=True)
    p = sub.add_parser("resolve"); common_args(p); p.add_argument("--key", action="append", required=True)
    p = sub.add_parser("plan-filter"); common_args(p)
    p.add_argument("--plan-log", required=True); p.add_argument("--root", action="append", required=True)
    p.add_argument("--out-dir", required=True)
    p = sub.add_parser("since")
    p.add_argument("--ledger", required=True); p.add_argument("--root", required=True)
    p.add_argument("--ops", default=os.environ.get("GUARD_SINCE_OPS", "pull"))
    p.add_argument("--margin", type=int, default=int(os.environ.get("GUARD_LEGACY_MARGIN", "3600")))
    a = ap.parse_args(argv)
    if a.cmd == "push":
        return cmd_push(a, filt)
    if a.cmd == "pull-extra":
        return cmd_push(a, filt, mode="pull-extra")
    if a.cmd == "pull":
        return cmd_pull(a)
    if a.cmd == "record":
        return cmd_record(a)
    if a.cmd == "resolve":
        return cmd_resolve(a)
    if a.cmd == "plan-filter":
        return cmd_plan_filter(a)
    if a.cmd == "since":
        print(epoch_to_iso(since_for(a.ledger, a.root, a.ops.split(), a.margin)))
        return 0
    ap.print_help()
    return 2


if __name__ == "__main__":
    sys.exit(main())
