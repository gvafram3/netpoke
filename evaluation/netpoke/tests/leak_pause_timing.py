#!/usr/bin/env python3
"""
REPORT-ONLY (Amendment 3 P3 attempt 2, user request 2026-12-13): WHEN, inside each pause, do the packets seen during pauses occur?
  leak_pause_timing.py CAPTURE_TXT MARKERS_TXT OFFSET_S [label]
Same inputs, same pause windows (pause >= 5 ms, fully inside the capture with room for the reference window) and same running
reference (an equally long window starting 10 ms after each pause_end) as leak_by_uptime.py, but NO 2 ms guard: every packet between
pause_start and pause_end is placed in a bin by its time since pause_start. leak_by_uptime.py's official LEAK excludes the first and last
2 ms of each pause (the guard against marker/clock misalignment), so packets in the 0-1 and 1-2 ms bins and in the last 2 ms are NOT in
the official number; they may be real (e.g. packets already past the qdisc when the gate closed) or clock misalignment. This tool does not
judge which; it changes no pass/fail rule.
Per bin: pause time covered (ms, summed over pauses), packets, bytes, packets per ms, that rate as % of the running rate, share of all
in-pause packets, number of pauses with >= 1 packet in the bin. Exit 1 if no pause window falls inside the capture (wrong clock offset).
"""
import re, sys, bisect
cap, mk, off = sys.argv[1], sys.argv[2], float(sys.argv[3]); label = sys.argv[4] if len(sys.argv) > 4 else cap
S, E = [], []
for l in open(mk, errors="replace"):
    m = re.search(r"pause_(start|end) uptime_s=([0-9.]+)", l)
    if m: (S if m.group(1) == "start" else E).append(float(m.group(2)) + off)
E.sort(); wins = []
for s in sorted(S):
    k = bisect.bisect_left(E, s)
    if k < len(E) and E[k] - s >= 0.005: wins.append((s, E[k]))
T, L = [], []
for l in open(cap, errors="replace"):
    m = re.match(r"(\d+\.\d+)\s.*?(?:length:? |tcp )(\d+)", l)
    if m: T.append(float(m.group(1))); L.append(int(m.group(2)))
if not T: print(f"{label}: no packets in capture"); sys.exit(1)
o = sorted(range(len(T)), key=T.__getitem__); T = [T[i] for i in o]; L = [L[i] for i in o]
C = [0]; [C.append(C[-1] + x) for x in L]
def tally(a, b):  # packets with a <= t < b
    i, j = bisect.bisect_left(T, a), bisect.bisect_left(T, b); return j - i, C[j] - C[i]
inside = [(s, e) for s, e in wins if s >= T[0] and e + (e - s) + 0.01 <= T[-1]]
if not inside:
    print(f"{label}: 0 of {len(wins)} pause windows fall inside the capture - clock offset wrong or no pauses"); sys.exit(1)
rp = rms = 0.0
for s, e in inside:
    r0 = e + 0.01; n, _ = tally(r0, r0 + (e - s)); rp += n; rms += (e - s) * 1000
run = rp / rms if rms else float("nan")
BINS = [(0, 1), (1, 2), (2, 5), (5, 10), (10, 20), (20, 1e9)]
rows = []
for lo, hi in BINS:
    ms = n = b = k = 0
    for s, e in inside:
        a, z = s + lo / 1000, min(e, s + hi / 1000)
        if z <= a: continue
        pn, pb = tally(a, z); ms += (z - a) * 1000; n += pn; b += pb; k += pn > 0
    rows.append((f"{lo}-{hi} ms" if hi < 1e9 else f">{lo} ms", ms, n, b, k))
ms = n = b = k = 0
for s, e in inside:
    a = max(s, e - 0.002); pn, pb = tally(a, e); ms += (e - a) * 1000; n += pn; b += pb; k += pn > 0
last = ("last 2 ms (overlaps)", ms, n, b, k)
tot = sum(r[2] for r in rows)
print(f"{label}: TIMING OF PACKETS INSIDE PAUSES (report-only, no guard): {len(inside)} pauses, running rate {run:.3f} pkt/ms,"
      f" {tot} packets inside pauses in total")
print(f"   {'since pause_start':<22}{'pause ms':>10}{'packets':>9}{'bytes':>11}{'pkt/ms':>9}{'% of run':>9}{'% of in-pause':>14}{'pauses w/ pkt':>15}")
for name, ms, n, b, k in rows + [last]:
    r = n / ms if ms else float("nan")
    print(f"   {name:<22}{ms:10.1f}{n:9d}{b:11d}{r:9.3f}{100 * r / run if run else float('nan'):8.1f}%"
          f"{(100 * n / tot if tot else 0):13.1f}%{k:9d} of {len(inside)}")
