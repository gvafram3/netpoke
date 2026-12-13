#!/usr/bin/env python3
"""P3 attempt 3: which saved service2 pod lives belong to an arm. Shared by p3_stepcheck.py, p3_check.py and analysis/extra_hold.py.

Rule (user-approved 2026-12-13, after P3 attempt 2 stopped on a previous session's pod):
  - a pod life belongs to the arm ONLY if its pod was CREATED AFTER the arm's start (strictly later, whole seconds, UTC). The creation
    time is the pod's metadata.creationTimestamp, recorded by save_pod_logs.sh in the 'created' column of the folder's index.tsv;
  - any other pod life is FOREIGN. It is excluded (and listed) only if it is byte-identical to a log of the same pod saved EARLIER by a
    known session, i.e. an 'arm-end' or a 'leak' (capture-session) log under one of the --known folders, outside this arm's own files.
    A foreign pod life without such a match FAILS;
  - a pod life whose creation time cannot be read (file name not in save_pod_logs.sh format, no index.tsv, no row, no 'created' value)
    is NOT ATTRIBUTABLE and FAILS.
Options taken out of the command line by parse(): --arm-start YYYY-MM-DDTHH:MM:SSZ (required), --known DIR (repeatable)."""
import glob, hashlib, os, re, sys

NAME = re.compile(r"^(\d{8}T\d{6}Z)_(.+?)_(service2-[a-z0-9-]+)\.log$")
ISO = re.compile(r"^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\dZ$")


def parse(argv):
    """Return (arm_start, known_dirs, remaining argv). Exits 2 if --arm-start is missing or malformed."""
    start, known, rest, i = None, [], [], 0
    while i < len(argv):
        if argv[i] == "--arm-start" and i + 1 < len(argv): start = argv[i + 1]; i += 2
        elif argv[i] == "--known" and i + 1 < len(argv): known.append(argv[i + 1]); i += 2
        else: rest.append(argv[i]); i += 1
    if not start or not ISO.match(start):
        print(f"--arm-start YYYY-MM-DDTHH:MM:SSZ is required (got {start!r}): pod lives are attributed by creation time",
              file=sys.stderr); sys.exit(2)
    return start, known, rest


def created_of(f):
    """(creationTimestamp, None) or (None, reason)."""
    m = NAME.match(os.path.basename(f))
    if not m: return None, "file name not in save_pod_logs.sh format"
    idx = os.path.join(os.path.dirname(os.path.abspath(f)), "index.tsv")
    if not os.path.exists(idx): return None, "no index.tsv next to it"
    rows = [l.rstrip("\n").split("\t") for l in open(idx, errors="replace")]
    if not rows or "created" not in rows[0]: return None, "index.tsv has no 'created' column"
    h = rows[0]; ci = h.index("created")
    for r in rows[1:]:
        d = dict(zip(h, r))
        if (d.get("utc"), d.get("tag"), d.get("pod")) == m.groups():
            c = r[ci] if ci < len(r) else ""
            return (c, None) if ISO.match(c) else (None, f"'created' value not readable ({c!r})")
    return None, "no index.tsv row for this file"


def _md5(f):
    return hashlib.md5(open(f, "rb").read()).hexdigest()


def attribute(files, arm_start, known_dirs):
    """files = the arm's candidate pod logs (its podlog folder + its capture-session logs).
    Returns (kept files in the given order, report lines, ok)."""
    own = {os.path.abspath(f) for f in files}
    known = []
    for d in known_dirs:
        for g in glob.glob(os.path.join(d, "**", "*.log"), recursive=True):
            m = NAME.match(os.path.basename(g))
            if m and m.group(2) in ("arm-end", "leak") and os.path.abspath(g) not in own: known.append((g, m))
    kept, lines, ok = [], [], True
    n_own = n_ex = n_bad = 0
    for f in files:
        b = os.path.basename(f); c, why = created_of(f)
        if c is None:
            lines.append(f"{b}: NOT ATTRIBUTABLE ({why}) -> FAIL"); ok = False; n_bad += 1; continue
        if c > arm_start:
            kept.append(f); n_own += 1; continue
        m = NAME.match(b); h = _md5(f)
        hit = [g for g, km in known if km.group(3) == m.group(3) and km.group(1) <= m.group(1) and _md5(g) == h]
        if hit:
            lines.append(f"{b}: FOREIGN (created {c}, not after the arm start {arm_start}): EXCLUDED, byte-identical to the earlier "
                         f"saved log {hit[0]}"); n_ex += 1
        else:
            lines.append(f"{b}: FOREIGN (created {c}, not after the arm start {arm_start}): NOT MATCHED to any earlier saved arm-end "
                         f"or capture-session log -> FAIL"); ok = False; n_bad += 1
    lines.append(f"ATTRIBUTION arm start {arm_start}: own {n_own}, foreign excluded {n_ex}, foreign unmatched or not attributable "
                 f"{n_bad} -> {'OK' if ok else 'NOT OK'}")
    return kept, lines, ok
