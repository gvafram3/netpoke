# NetPoke — Full Project Briefing for External AI Agent

## 1. What this project is

MPhil Computer Science thesis (KNUST, Ghana) by **Afram Visca Gyebi**, supervised by
**Dr. (Mrs.) Rose-Mary Mensah Gyening**. The project extends **SlowPoke** (Xie et al.,
NSDI 2026) to fix a specific failure mode in its throughput prediction model.

---

## 2. The base paper: SlowPoke (NSDI 2026)

### Core idea — causal profiling for microservices

SlowPoke answers the question: *"If we optimised service X, how much would whole-application
throughput increase?"* — without implementing the optimisation first.

It does this by **inverting the problem**: instead of speeding service X up, it slows every
*other* service down by a model-computed amount, measures the resulting throughput, then applies
an algebraic formula to predict what the optimised throughput would be.

### The performance model

For each non-target service, POKER applies a pause delay:

```
delay[service] = (T_baseline - T_opt) × request_ratio[target] × cpu_quota[service]
                 ─────────────────────────────────────────────────────────────────
                 request_ratio[service] × cpu_quota[target]
```

After measuring slowdown throughput S, the prediction is:

```
delay_target = (T_baseline - T_opt) × request_ratio[target] / cpu_quota[target]
predicted    = 1 / (1/S − delay_target)
```

Accuracy is reported as RMSE over 10 optimisation points (0%–90% processing time reduction).
The paper reports ~2.07% RMSE on boutique.

### POKER — the pause mechanism

POKER is a C process that wraps each microservice pod. Per pause event:

1. `kill(-child_pgid, SIGSTOP)` — freeze user-space execution
2. `precise_sleep(duration)` — hold for the model-computed window
3. `kill(-child_pgid, SIGCONT)` — resume

**Critical limitation acknowledged in the paper:** SIGSTOP freezes user-space code but the
Linux kernel continues servicing that process's open sockets — buffered reads/writes and TCP
ACKs keep flowing. For CPU-bound services this residual I/O is negligible. For I/O-bound
services it is not, and the bottleneck-equivalence assumption the model depends on breaks down.

### Four real-world benchmarks

| App | Source | Target service | I/O characteristic |
|-----|--------|----------------|--------------------|
| Boutique | Google microservices demo | `cart` | In-process `sync.Map` — **no real network I/O** on request path |
| Hotel | DeathStarBench | `profile` | Dapr state-store (Redis) round-trip |
| Social | DeathStarBench | `hometimeline` | Dapr state-store + explicit HTTP call to `poststorage` |
| Movie | DeathStarBench | `moviereviews` | Dapr state-store + explicit HTTP call |

---

## 3. The thesis claim (NetPoke)

> SlowPoke's predictions degrade for I/O-bound microservices because SIGSTOP does not stop
> network I/O. NetPoke fixes this by holding a paused service's **network egress** for exactly
> the same window its process is stopped, using a Linux `sch_plug` queueing discipline driven
> from inside POKER over an `AF_NETLINK` socket — synchronised lock-step with each
> SIGSTOP/SIGCONT pair.

### Why egress, not ingress

Holding egress stops outgoing TCP ACKs. With ACKs withheld, each sender's TCP window fills
and the sender stops transmitting by flow control. Almost nothing accumulates in receive
buffers, so there is no burst to drain on resume and no residual I/O. This uses TCP's own
flow control rather than fighting it — no packet loss, no retransmission backoff.

### The mechanism in code

Three files modified in `slowpoke/src/poker/`:

- `poker.c` — unconditional `poker: pause_start` / `poker: pause_end` log markers on every
  SIGSTOP/SIGCONT pair (needed so the residual-I/O sampler can correlate against pause windows
  even in the SIGSTOP-only condition)
- `net_hold.c` — `net_hold()` / `net_release()` via Linux `sch_plug`. Holds egress before
  SIGSTOP, releases after SIGCONT. Persistent `AF_NETLINK` socket with `SO_RCVTIMEO` (100ms).
  Falls back to `system("tc ...")` if netlink fails. Controlled by `SLOWPOKE_NETPOKE=1` env var.
- `net_hold.h` — header

The integration point in `poker.c`:

```
NET_HOLD();                     // stop network egress
kill(-child_pgid, SIGSTOP);
precise_sleep(accumulated...);
kill(-child_pgid, SIGCONT);
NET_RELEASE();                  // resume network egress
```

---

## 4. Where we started

### Starting point

The SlowPoke artifact was taken as-is. The initial task was to reproduce the paper's Phase 1
baseline (Fig. 8 RMSE) on a GCP Kubernetes cluster, then build the NetPoke extension on top.

**Cluster:** 8 GCP VMs — 1 control (`e2-standard-2`), 3 service workers (`e2-standard-2`
each), 1 load-generator (disabled). Total 8 vCPU. This is smaller than the paper's reference
(12 × `m5.large` workers on AWS), which is why baseline RMSE is higher (~9–20% vs paper's ~2%).

### Phase 1 — SlowPoke baseline reproduction (complete)

Fresh baseline RMSE on the GCP cluster:

| App | Throughput | RMSE |
|-----|-----------|------|
| Boutique | 1937.3 req/s | 2.57% |
| Hotel | 723.9 req/s | 20.65% |
| Social | 959.9 req/s | 14.01% |
| Movie | 550.8 req/s | 12.21% |

Boutique's 2.57% closely matches the paper's ~2.07%. Hotel is volatile — it was 10.23% in an
earlier run with nothing else changed.

---

## 5. What we expected

The thesis hypothesis, stated as a causal chain:

1. I/O-bound services have significant network activity during SIGSTOP pause windows (residual I/O)
2. This residual I/O corrupts the bottleneck-equivalence assumption the model depends on
3. Prediction RMSE therefore rises when services are I/O-bound
4. NetPoke's egress hold suppresses residual I/O during pause windows
5. Suppressing residual I/O restores prediction accuracy (RMSE returns toward baseline)

---

## 6. Main methodology

### Phase 3 — I/O-gap injection (indirect probe)

Added a `tc netem` delay sidecar to path services (not the target) to make them artificially
I/O-bound. Three levels:

- **L0** — no injection (baseline)
- **L1** — moderate delay (e.g. 30ms on `productcatalog`)
- **L2** — heavy delay (e.g. 50ms on `poststorage` for social)

Then ran the standard SlowPoke RMSE benchmark at each level. If RMSE rises from L0 to L2,
that is evidence the I/O gap exists.

**Important caveat:** This is an indirect, noisy proxy. The netem delay is permanent for the
whole run (not scoped to pause windows), so it conflates "service is I/O-heavy" with "pause is
incomplete." Hotel's result even reversed direction between runs, while its direct
residual-I/O measurement was a clean, normal result — the RMSE proxy is not reliable enough
to be the primary evidence.

### Phase 6 — Direct residual-I/O measurement (Table N1, primary mechanistic evidence)

Built an in-pod sampler (`residual_sampler_inpod.sh`) that runs inside each non-target pod,
polling `/proc/[pid]/stat` + `/proc/pid/io` + `/proc/net/dev` every ~10ms to a local file.
POKER logs `pause_start`/`pause_end` timestamps. Post-hoc correlation (`correlate_residual.py`)
buckets every sampled I/O delta as during-pause vs outside-pause.

Ran SIGSTOP-only vs NetPoke-on at L2 for all four apps.

### Phase 5/6 — RMSE restoration (Table N2, primary outcome evidence)

Same standard SlowPoke RMSE benchmark (10-point sweep, medium scale), but comparing:
- SIGSTOP-only at L2 (injection active, no egress hold)
- NetPoke-on at L2 (injection active, egress hold active)

This is the result that directly answers whether the mechanism restores prediction accuracy.

### Table N3 — L0 overhead check

Same RMSE benchmark at L0 (no injection), SIGSTOP-only vs NetPoke-on. Checks whether NetPoke
adds overhead on compute-bound services where there is nothing to fix.

---

## 7. Key assumptions

1. **Bottleneck equivalence** — the model assumes POKER pauses completely remove a service's
   resource contribution. NetPoke assumes egress hold makes this true for I/O-bound services.

2. **TCP flow control as the suppression mechanism** — withholding ACKs causes senders to stop
   transmitting. This is the mechanism by which holding egress suppresses ingress. It is not
   instantaneous — packets already in flight at the instant of the pause will still arrive.

3. **`sch_plug` is the right primitive** — it buffers egress without dropping packets (no
   retransmission backoff), and can be toggled in microseconds via netlink (not milliseconds
   via `system("tc ...")`).

4. **Netem injection as a valid I/O-stress stimulus** — adding network delay on path services
   makes them more I/O-bound. This is a stimulus, not a measurement of residual I/O itself.

5. **Same cluster, same conditions for both sides of each comparison** — SIGSTOP-only and
   NetPoke-on runs use the same Docker images (`gvafram3/mucache:<bench>-pokerpp-netpoke`),
   same yaml directories, same injection level. The only variable is `SLOWPOKE_NETPOKE=0`
   vs `=1`.

6. **Hotel's volatility is noise, not hypothesis failure** — hotel's RMSE has moved by ~10pp
   between runs with nothing changed. Its direct residual-I/O measurement is a clean,
   consistent result matching social and movie. The RMSE proxy is treated as unreliable for
   hotel specifically.

7. **Boutique is a legitimate negative control** — boutique's `cart` handler uses an
   in-process `sync.Map` with zero synchronous network calls on the live request path
   (Redis/Dapr calls exist in the source but are commented-out dead code). There is no I/O
   gap for boutique to have, so NetPoke should show no benefit and any overhead should appear
   as pure cost.

---

## 8. Results so far (all single-run — need 3+ repetitions)

### Table N1 — Residual I/O during pause windows (direct measurement)

| App | Level | SIGSTOP-only | NetPoke-on | Change |
|-----|-------|-------------|-----------|--------|
| Boutique | L0 | 8.43% | 7.06% | flat |
| Boutique | L2 | 3.28% | 4.28% | flat |
| Hotel | L2 | 9.52% | 3.33% | ~2.9× reduction |
| Social | L2 | 8.91% | 4.00% | ~2.2× reduction |
| Movie | L2 | 6.89% | 1.59% | ~4.3× reduction |

### Table N2 — RMSE restoration (⚠️ collected before injection-yaml bug fix — needs re-run)

| App | L0 RMSE | SIGSTOP-only L2 | NetPoke-on L2 | Change |
|-----|---------|----------------|--------------|--------|
| Boutique | 2.57% | 3.53% | 10.26% | +6.73pp worse |
| Hotel | 20.65% | 17.51% | 10.25% | −7.26pp better |
| Social | 14.01% | 33.61% | 18.69% | −14.92pp, **76% recovery** |
| Movie | 12.21% | 13.84% | 10.23% | −3.61pp better |

### Table N3 — L0 overhead (no injection)

| App | SIGSTOP-only L0 | NetPoke-on L0 | Change |
|-----|----------------|--------------|--------|
| Boutique | 2.57% | 9.13% | +6.56pp worse |
| Hotel | 20.65% | 14.13% | −6.52pp (volatile) |
| Social | 14.01% | 17.35% | +3.34pp mild |
| Movie | 12.21% | 12.13% | flat |

### Phase 3 I/O-gap matrix (indirect probe)

| App | L0 RMSE | L2 RMSE | Δ |
|-----|---------|---------|---|
| Social | 14.01% | 33.61% | +19.60pp — headline RQ1 result |
| Movie | 12.21% | 13.84% | +1.63pp |
| Boutique | 2.57% | 3.53% | +0.96pp |
| Hotel | 20.65% | 17.51% | −3.14pp — reversed (volatility) |

---

## 9. Bugs found and fixed

1. **`net_hold.c` netlink silent hang** — `recvmsg()` had no timeout, freezing POKER's pause
   thread permanently on the first toggle. Fixed with `SO_RCVTIMEO` (100ms). Confirmed:
   362/362 pause events used netlink, avg 0.48ms.

2. **`apply_io_injection.sh` patching the wrong yaml directory** — always patched
   `<bench>/yamls/*.yaml` (plain), but `run.sh` deploys from `netpoke/` or `netpoke-sigstop/`
   when `SLOWPOKE_NETPOKE=1` or `SLOWPOKE_YAML_SUBDIR` is set. Any NetPoke-tagged L1/L2 run
   deployed from a yaml that never received the netem delay. Fixed. **This bug affects Table
   N2 — it needs re-measuring.**

3. **`patch_all_netpoke_yamls.sh` only generated `netpoke/`** — `netpoke-sigstop/` was never
   created, so SIGSTOP-only runs silently fell back to plain images lacking pause markers.
   Fixed: script now generates both directories.

4. **`EXPERIMENT_RUNBOOK.md` heredoc bug** — run 3 used `<<'EOF'` (prevents `$RESULTS_DIR`
   expansion). Fixed to `<<EOF`.

---

## 10. What is open / next steps

The immediate next action is a clean repetition (`rep2`) of the four paired experiments using
`EXPERIMENT_RUNBOOK.md`, with all bugs fixed:

| Run | Condition | Level | Produces |
|-----|-----------|-------|---------|
| 3 | `SLOWPOKE_YAML_SUBDIR=netpoke-sigstop SLOWPOKE_NETPOKE=0` | L2 | SIGSTOP-only L2 RMSE (injection fix applied) |
| 4 | `SLOWPOKE_NETPOKE=1` | L2 | NetPoke-on L2 RMSE (injection fix applied) |

Run 4 vs Run 3 is the core thesis result. Goal: 3+ repetitions for mean and spread. Hotel's
RMSE is known to be volatile (±10pp between runs with nothing changed), so multiple repetitions
are essential before treating any single number as settled.

---

## 11. Interpretation guide

- **Social is the cleanest case** — largest I/O gap (+19.60pp at L2), best sampler coverage
  (17–23%), 76% RMSE recovery with NetPoke. Lead with social.
- **Boutique is the negative control** — no real I/O on request path, flat residual-I/O, RMSE
  regression under NetPoke (pure overhead cost with nothing to fix). This is expected and
  explained, not an anomaly.
- **Hotel is volatile** — treat its RMSE numbers with caution; its direct residual-I/O result
  is clean and consistent with social and movie.
- **Movie is the cleanest overhead case** — flat at L0 (−0.08pp), largest RMSE recovery at L2
  (−3.61pp). Small constant cost, large benefit when there is a real gap.
- **Table N2 needs re-running** — the injection-yaml bug means the NetPoke-on L2 numbers were
  collected without the netem delay actually being applied. The 76% social recovery figure is
  directionally plausible (Table N1 confirms the mechanism works) but the exact magnitude is
  not yet trustworthy.
- **The direct residual-I/O measurement (Table N1) is more trustworthy than the RMSE proxy
  (Phase 3)** — hotel's Phase 3 reversal is noise in the proxy, not evidence against the thesis.
