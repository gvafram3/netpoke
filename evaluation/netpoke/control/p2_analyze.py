#!/usr/bin/env python3
"""Amendment 3 P2 result, as declared (AMENDMENT3_DRAFT.md, P2 declaration and the user's replacement rule).

  p2_analyze.py points.tsv

PRIMARY: all valid runs, original schedule plus replacement runs (block R). It must have the declared counts: 3 uncapped runs per
level and 2 per cap per level; otherwise it is reported as INCOMPLETE.
FOR THE RECORD: only the valid runs of the original schedule (blocks 1-3, no replacements).
Plateau rule: (a) mean(760, cap) >= 0.97 x mean(760, U) and (b) mean(400, cap) <= 0.85 x mean(400, U).
Verdict: exactly one candidate passes -> that cap; none or several -> "stop and ask the user".
If the two verdicts differ, the last line says so: stop and ask the user. Exit code 0 = same verdict, 1 = different or incomplete."""
import csv, sys

rows = list(csv.DictReader(open(sys.argv[1]), delimiter="\t"))
SETS, LEVELS, NEED = ["U", "150", "175", "200"], ["760", "400"], {"U": 3, "150": 2, "175": 2, "200": 2}

def runs(use_replacements):
    v = {}
    for r in rows:
        if r["block"] == "R" and not use_replacements: continue
        try: x = float(r["req_s"])
        except ValueError: continue
        v.setdefault((r["setting"], r["level_us"]), []).append((r["block"], x))
    return v

def report(title, v, check_counts):
    print(f"\n=== {title}")
    complete = True
    for s in SETS:
        for pt in LEVELS:
            x = v.get((s, pt), [])
            note = "" if len(x) == NEED[s] else f"   <- {len(x)} run(s), declared {NEED[s]}"
            if check_counts and len(x) != NEED[s]: complete = False
            mean = sum(a for _, a in x) / len(x) if x else float("nan")
            print(f"  {s:>4} Mbit/s {pt} us: " + " ".join(f"{a:.2f}(b{b})" for b, a in x) + f"   mean {mean:.2f}{note}")
    m = lambda s, pt: sum(a for _, a in v[(s, pt)]) / len(v[(s, pt)]) if v.get((s, pt)) else None
    U760, U400 = m("U", "760"), m("U", "400")
    print(f"  uncapped reference: 760 us {U760:.2f} req/s, 400 us {U400:.2f} req/s" if U760 and U400 else "  uncapped reference missing")
    print("  CAP   760 ratio (a: >= 0.97)   400 ratio (b: <= 0.85)   both")
    passing = []
    for s in SETS[1:]:
        a, b = m(s, "760"), m(s, "400")
        if None in (a, b, U760, U400): print(f"  {s}   incomplete"); continue
        ra, rb = a / U760, b / U400; ok = ra >= 0.97 and rb <= 0.85
        passing.append(s) if ok else None
        print(f"  {s}   {ra:.4f} {'pass' if ra >= 0.97 else 'FAIL'}           {rb:.4f} {'pass' if rb <= 0.85 else 'FAIL'}           {'PASS' if ok else 'fail'}")
    verdict = (f"cap = {passing[0]} Mbit/s" if len(passing) == 1 else
               "no candidate passes -> stop and ask the user" if not passing else
               f"several pass ({', '.join(passing)}) -> stop and ask the user")
    if check_counts and not complete: verdict = "INCOMPLETE (declared counts not reached) -> stop and ask the user"
    print(f"  passing: {', '.join(passing) or 'none'}   VERDICT: {verdict}")
    return verdict

p = report("PRIMARY: original schedule + replacement runs (declared counts required)", runs(True), True)
o = report("FOR THE RECORD: original schedule only (no replacements)", runs(False), False)
same = p == o
print("\nVERDICTS " + ("AGREE: " + p if same else f"DIFFER: primary [{p}] vs original-only [{o}] -> STOP AND ASK THE USER"))
sys.exit(0 if same and not p.startswith("INCOMPLETE") else 1)
