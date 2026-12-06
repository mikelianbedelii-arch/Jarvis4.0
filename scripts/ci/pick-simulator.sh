#!/usr/bin/env bash
# Prints the UDID of the newest available iPhone simulator (no hard-coded device names).
set -euo pipefail
xcrun simctl list devices available -j | python3 -I -c '
import json, re, sys
data = json.load(sys.stdin)["devices"]
best = None
for runtime, devices in data.items():
    m = re.search(r"iOS-(\d+)-(\d+)", runtime)
    if not m:
        continue
    version = (int(m.group(1)), int(m.group(2)))
    for d in devices:
        if d.get("isAvailable") and d["name"].startswith("iPhone"):
            # prefer newest runtime, then a plain/Pro model name (stable sort key)
            key = (version, d["name"])
            if best is None or key > best[0]:
                best = (key, d["udid"], d["name"], runtime)
if best is None:
    sys.exit("no available iPhone simulator found")
print(best[1])
print("picked: %s (%s)" % (best[2], best[3]), file=sys.stderr)
'
