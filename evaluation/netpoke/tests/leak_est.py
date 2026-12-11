"""Leak estimator with placebo windows and per-pause distribution (analysis plan section 6; supervisor point 6).
Pure functions (no root, no network) so they can be unit-tested. A packet is (t_seconds, is_data, payload_bytes).

Cycle = {'ref': (a,b), 'win': (c,d), 'kind': 'pause'|'placebo'}.
  ref  = a running window of the same length BEFORE the window under test
  win  = a real pause (kind 'pause', SIGSTOP + optional hold) or a PLACEBO (kind 'placebo': nothing is paused; true value is 100% of ref's rate by construction)
Leak of one cycle (packets) = packets in win / packets in ref  (x100, %).  Placebo cycles show what this estimator returns when the TRUE answer is 'no change',
i.e. its noise and bias for that traffic pattern. A leak is only called resolved if it is outside the placebo spread."""
import statistics as st

def count(pkts, a, b):
    n = by = 0
    for t, isd, pl in pkts:
        if a <= t <= b: n += 1; by += pl
    return n, by

def quart(v):
    v = sorted(v)
    if not v: return (float('nan'),) * 5
    q = lambda p: v[min(len(v) - 1, int(round(p * (len(v) - 1))))]
    return (v[0], q(.25), st.median(v), q(.75), v[-1])

def overlaps(cycles, guard=0.0):
    """number of pairs of windows (ref and win of all cycles) that overlap each other; must be 0"""
    w = sorted([(c['ref'][0], c['ref'][1]) for c in cycles] + [(c['win'][0], c['win'][1]) for c in cycles])
    return sum(1 for x, y in zip(w, w[1:]) if y[0] < x[1] - guard)

def analyze(pkts, cycles, guard=0.003):
    rows = {'pause': [], 'placebo': []}
    for c in cycles:
        ra, rb = c['ref']; wa, wb = c['win']
        r = count(pkts, ra + guard, rb - guard); w = count(pkts, wa + guard, wb - guard)
        if r[0] > 0: rows[c['kind']].append((100.0 * w[0] / r[0], w[0], r[0], w[1], r[1]))
    out = {'overlaps': overlaps(cycles)}
    for k, v in rows.items():
        out[k] = {'n': len(v), 'quartiles': quart([x[0] for x in v]),
                  'aggregate': (100.0 * sum(x[1] for x in v) / sum(x[2] for x in v)) if v and sum(x[2] for x in v) else float('nan')}
    return out

def verdict(res):
    """Plain wording: is the pause leak distinguishable from the placebo spread? (descriptive, no test statistic)"""
    p, q = res['pause'], res['placebo']
    if not p['n'] or not q['n']: return "not enough windows"
    pl, ph = q['quartiles'][1], q['quartiles'][3]; pm = p['quartiles'][2]
    if pl <= pm <= ph: return f"pause median {pm:.1f}% lies inside the placebo interquartile range ({pl:.1f}..{ph:.1f}%): leak NOT resolved by this estimator"
    return f"pause median {pm:.1f}% lies outside the placebo interquartile range ({pl:.1f}..{ph:.1f}%)"
