#!/usr/bin/env python3
"""Traffic source that runs inside the test 'pod' (leak validation). usage: pod_sender.py PATTERN SEED HOST PORT
PATTERN: constant (as fast as possible, like the original test) | bursty (on/off with exponential durations, mean 40 ms on / 40 ms off) |
         ramp (rate swings smoothly between about 5% and 100%, period 0.6 s) | poisson (1448-byte messages, exponential gaps, mean 1 ms)"""
import socket, sys, time, random, math
pattern, seed, host, port = sys.argv[1], int(sys.argv[2]), sys.argv[3], int(sys.argv[4])
random.seed(seed)
s = socket.create_connection((host, port)); buf = b"x" * 65536; small = b"x" * 1448
try:
    if pattern == "constant":
        while True: s.sendall(buf)
    elif pattern == "bursty":
        while True:
            end = time.perf_counter() + random.expovariate(1 / 0.040)
            while time.perf_counter() < end: s.sendall(small * 8)
            time.sleep(random.expovariate(1 / 0.040))
    elif pattern == "ramp":
        t0 = time.perf_counter()
        while True:
            f = 0.525 + 0.475 * math.sin(2 * math.pi * (time.perf_counter() - t0) / 0.6)   # 0.05 .. 1.0
            s.sendall(small * 8); time.sleep(0.004 * (1 - f) / f if f > 0.05 else 0.08)
    elif pattern == "poisson":
        nxt = time.perf_counter()
        while True:
            nxt += random.expovariate(1 / 0.001); d = nxt - time.perf_counter()
            if d > 0: time.sleep(d)
            s.sendall(small)
    else: sys.exit("unknown pattern")
except (BrokenPipeError, ConnectionResetError):
    pass   # the sink closed first at teardown: normal end, not an error
