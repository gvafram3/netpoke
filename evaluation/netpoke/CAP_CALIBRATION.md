# Network cap calibration, Stockholm re-run (2026-12-08)

Setting: AWS eu-north-1, m5.2xlarge control/client, m5.large workers (Xeon Platinum 8175M), Ubuntu 24.04.5, kernel 7.0.0-1021-aws,
Kubernetes 1.29.14, Weave Net. The cap is an htb class on the paused node (worker2) for Weave's UDP ports 6783/6784, with the
bottleneck queue as its leaf. Ground-truth runs only (no slowdown, no prediction), 20 s wrk, 8 threads, 512 connections.
One run per cell unless stated; run-to-run spread of the uncapped runs is about 1% at 520 us and about 2% at 400 us.

## Frozen values (chosen by the fallback rule below, after three rounds)

    cap = 230 Mbit/s, htb burst = cburst = 64000 bytes, deep queue = fq_codel
    apply:  NETCAP_BURST=64000 ~/kit/control/ctl_netcap.sh 230

## Measurements

Uncapped ground truth (req/s): 760 us 1698 / 1654; 520 us 2125 (2026-12-07), 2084 / 2113 / 2088 (2026-12-08); 400 us 2441, 2451, 2377, 2469, 2388.
Wire bytes per request on worker2 (uncapped): 9,755 at 400 us, 9,775 at 760 us (about 78.1 kbit/request, including Weave encapsulation).
Reference at 520 us = mean of the three 2026-12-08 uncapped runs = 2094.8 req/s; at 400 us = 2411.5 req/s.

| Setting (rate / burst) | 520 us req/s | ratio to reference | 400 us req/s | ratio to reference | fq_codel drops |
|---|---|---|---|---|---|
| 175 / default (1600 b) | 1809 to 1826 | 0.86 to 0.87 | 1971 | 0.82 | 5,944 |
| 200 / default | 1915 | 0.914 | 2044 | 0.847 | 5,881 |
| 215 / default | 1926 | 0.920 | 2131 | 0.884 | 2,685 |
| 230 / default | 1989 | 0.950 | 2131 | 0.884 | 1,530 |
| 200 / 16000 | 1928 | 0.920 | 2044 | 0.847 | 4,841 |
| 215 / 16000 | 1927 | 0.920 | 2097 | 0.870 | 2,853 |
| 230 / 16000 | 1979 | 0.945 | 2126 | 0.882 | 836 |
| 200 / 64000 | 1933 | 0.923 | 2086 | 0.865 | 5,041 |
| 215 / 64000 | 1218 (anomaly, cause unknown) | 0.581 | 2091 | 0.867 | 1,583 |
| 230 / 64000 | 2005 | 0.957 | 2187 | 0.907 | 918 |
| 1000 / 16000 (non-binding), run A | 2104 | 1.004 | 2365 | 0.981 | 0 |
| 1000 / 16000 (non-binding), run B | 2104 | 1.004 | 2404 | 0.997 | 0 |

(Round 1 used the repo script's default burst; drop counts cover all levels run in that setting. Capped values at 520 us for 175 are two runs.)

Capped runs at 175 Mbit/s: peak wire rate 143.0 Mbit/s at 520 us (82% of the configured rate); bytes per request 9,880 (+1.2% over uncapped).
Weave pod restart counts were unchanged across the three rounds (control 3, worker0 3, worker1 2, worker2 2).

## Rules declared before each round (kept as written)

Round 1 and 2 selection rule: the smallest candidate whose 520 us throughput is at least 97% of the uncapped reference, and whose 400 us
throughput is at most 95% of it. If none qualifies, stop and discuss.
Declared before round 3 (the non-binding diagnostic): if the non-binding reference at 520 us were below 97% of uncapped, use it as the reference
and re-evaluate the candidates already measured (post hoc). If that did not apply, or nothing passed, use the best candidate already measured on the
two criteria. No further rounds.

## Outcome

- No candidate met the 97% test at 520 us (best 0.957). All candidates in rounds 1 and 2 met the 400 us test.
- The non-binding runs were within 1% of uncapped, so the qdisc structure itself costs no throughput and the declared condition did not apply.
- Fallback applied: 230 Mbit/s with burst 64000 (best on the two criteria: 0.957 and 0.907). Chosen after seeing the data.
- The burst setting (1600 b, 16000 b, 64000 b) made no measurable difference at 230 Mbit/s (1989, 1979, 2005 req/s at 520 us).
- Observation, not an established mechanism: throughput falls as the limit is approached, with drops, even when the average rate is below the limit.
  That is consistent with bursty arrivals queueing at the shaper before average utilisation reaches 100%, and with senders backing off after drops.
- The 64000 / 215 Mbit/s run at 520 us is kept as an unexplained anomaly; it was not selected.

Ground truth in every later arm run is measured through the same cap and the same queue as that arm's slowdown run.
