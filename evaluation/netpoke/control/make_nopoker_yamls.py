#!/usr/bin/env python3
"""Make yamls-nopoker from yamls-freeze: the service runs WITHOUT poker (no pause machinery at all), for the overhead test (plan section 8).
usage: make_nopoker_yamls.py "<child command as printed by: kubectl exec deploy/service2 -- tr '\\0' ' ' < /proc/1/cmdline, minus the poker path>"
Only the container 'command' changes; image, env and every other setting stay as in the freeze arm. If the service needs poker's FIFO or env
(SLOWPOKE_FIFO_RECOVER_PATH) it may fail to start: then the 'machinery absent' configuration is reported as not possible, not faked."""
import sys, os, shlex, yaml
cmd = shlex.split(sys.argv[1]); base = os.path.expanduser("~/slowpoke/evaluation/mutex"); src, out = f"{base}/yamls-freeze", f"{base}/yamls-nopoker"
os.makedirs(out, exist_ok=True)
for fn in sorted(os.listdir(src)):
    if not fn.endswith(".yaml"): continue
    docs = list(yaml.safe_load_all(open(f"{src}/{fn}")))
    for d in docs:
        if d and d.get("kind") == "Deployment":
            c = d["spec"]["template"]["spec"]["containers"][0]; c["command"] = cmd; c.pop("args", None)
    yaml.safe_dump_all(docs, open(f"{out}/{fn}", "w"), default_flow_style=False, sort_keys=False)
print("wrote", out, "command:", cmd)
