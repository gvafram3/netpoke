#!/usr/bin/env python3
"""Test helper: write save_pod_logs.sh-style index.tsv files (with the 'created' column) for synthetic pod logs.
  p3_mkindex.py ROOT AFTER_TIME [BEFORE_SUBSTRING BEFORE_TIME]
Every folder under ROOT holding *.log files named <utc>_<tag>_<service2-pod>.log gets an index.tsv; created = AFTER_TIME, or BEFORE_TIME
for files whose pod name contains BEFORE_SUBSTRING (the stray pods of the tests)."""
import os, re, sys
root, after = sys.argv[1], sys.argv[2]; bsub, before = (sys.argv[3], sys.argv[4]) if len(sys.argv) > 4 else (None, None)
NAME = re.compile(r"^(\d{8}T\d{6}Z)_(.+?)_(service2-[a-z0-9-]+)\.log$")
for d, _, fs in os.walk(root):
    rows = [NAME.match(f) for f in sorted(fs)]
    rows = [m for m in rows if m]
    if not rows: continue
    with open(os.path.join(d, "index.tsv"), "w") as o:
        o.write("utc\ttag\tpod\tlines\tbytes\tcomplete\tkubectl_rc\tcreated\n")
        for m in rows:
            c = before if bsub and bsub in m.group(3) else after
            o.write(f"{m.group(1)}\t{m.group(2)}\t{m.group(3)}\t0\t0\tyes\t0\t{c}\n")
