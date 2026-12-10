#!/usr/bin/env python3
"""Parse a sampler.sh capture and, optionally, match it to poker's pause lines.
usage: sampler_report.py SAMPLER.txt [POKER_LOG.txt] [--rate-mbit 230]
 - parses every sample: plug backlog (bytes, packets), plug drops/requeues, leaf backlog/drops
 - POKER_LOG: any text with lines 'poker: pause_start uptime_s=X' / 'poker: pause_end uptime_s=Y' (e.g. kubectl logs of the paused pod)
   -> per pause: max plug backlog, max leaf backlog, drop deltas, estimated leaf queueing delay = backlog / rate (labelled an ESTIMATE).
Without POKER_LOG it prints the overall samples summary only."""
import re, sys, statistics as st
args = [a for a in sys.argv[1:] if not a.startswith('--')]
rate = 230.0
if '--rate-mbit' in sys.argv: rate = float(sys.argv[sys.argv.index('--rate-mbit') + 1])
def parse(path):
    S, cur, sec, blk = [], None, None, False
    for ln in open(path, errors='replace'):
        ln = ln.rstrip('\n')
        m = re.match(r'T (\d+\.?\d*)', ln)
        if m:
            cur = {'t': float(m.group(1)), 'plug': None, 'leaf': None}; S.append(cur); sec = None; continue
        if cur is None: continue
        if ln == 'PLUG': sec = 'plug'; continue
        if ln == 'LEAF': sec = 'leaf'; continue
        if sec is None: continue
        if ln.startswith('qdisc'):
            ok = ('plug' in ln) if sec == 'plug' else True      # in the plug section only the plug block counts
            blk = ok
            if ok and cur[sec] is None: cur[sec] = {'bytes': 0, 'pkts': 0, 'drops': 0, 'requeues': 0, 'sent': 0}
            continue
        if not blk or cur[sec] is None: continue
        d = cur[sec]
        m = re.search(r'Sent (\d+) bytes (\d+) pkt \(dropped (\d+)', ln)
        if m: d['sent'] = int(m.group(2)); d['drops'] = int(m.group(3)); continue
        m = re.search(r'backlog (\d+)b (\d+)p requeues (\d+)', ln)
        if m: d['bytes'] = int(m.group(1)); d['pkts'] = int(m.group(2)); d['requeues'] = int(m.group(3))
    return S
S = parse(args[0])
print(f'{len(S)} samples, {S[-1]["t"]-S[0]["t"]:.1f} s' if S else 'no samples')
pl = [s['plug'] for s in S if s['plug']]; lf = [s['leaf'] for s in S if s['leaf']]
if pl: print(f'plug: samples {len(pl)}, max backlog {max(x["bytes"] for x in pl)} B / {max(x["pkts"] for x in pl)} pkts, drops {pl[-1]["drops"]-pl[0]["drops"]}')
if lf: print(f'leaf: samples {len(lf)}, max backlog {max(x["bytes"] for x in lf)} B / {max(x["pkts"] for x in lf)} pkts, drops {lf[-1]["drops"]-lf[0]["drops"]}')
if len(args) > 1:
    txt = open(args[1], errors='replace').read()
    starts = [float(x) for x in re.findall(r'pause_start uptime_s=([\d.]+)', txt)]
    ends = [float(x) for x in re.findall(r'pause_end uptime_s=([\d.]+)', txt)]
    n = min(len(starts), len(ends)); rows = []
    for a, b in zip(starts[:n], ends[:n]):
        w = [s for s in S if a <= s['t'] <= b]
        if not w: continue
        mp = max((s['plug']['bytes'] for s in w if s['plug']), default=0)
        ml = max((s['leaf']['bytes'] for s in w if s['leaf']), default=0)
        dl = [s['leaf']['drops'] for s in w if s['leaf']]; dp = [s['plug']['drops'] for s in w if s['plug']]
        rows.append((b - a, len(w), mp, ml, (dl[-1] - dl[0]) if dl else 0, (dp[-1] - dp[0]) if dp else 0))
    print(f'pauses matched to samples: {len(rows)} of {n} (a pause shorter than 100 ms may have no sample)')
    if rows:
        def q(v): v = sorted(v); return v[len(v)//2], v[-1]
        print('per-pause (median / max): length s %.4f / %.4f; plug backlog B %d / %d; leaf backlog B %d / %d; leaf drops %d / %d; plug drops %d / %d' % (
            *q([r[0] for r in rows]), *q([r[2] for r in rows]), *q([r[3] for r in rows]), *q([r[4] for r in rows]), *q([r[5] for r in rows])))
        mb = max(r[3] for r in rows)
        print(f'estimated leaf queueing delay at max backlog: {mb*8/(rate*1e6)*1000:.2f} ms at {rate:g} Mbit/s (ESTIMATE = backlog / rate)')
