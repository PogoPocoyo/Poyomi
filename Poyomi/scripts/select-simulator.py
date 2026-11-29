#!/usr/bin/env python3
"""Print the UDID of the best available iPhone simulator (newest runtime, preferred models first)."""
import json
import re
import subprocess
import sys

data = json.loads(subprocess.check_output(["xcrun", "simctl", "list", "devices", "available", "-j"]))
preferred = ["iPhone 17 Pro", "iPhone 16 Pro", "iPhone 15 Pro", "iPhone 17", "iPhone 16"]
candidates = []
for runtime, devices in data["devices"].items():
    if "iOS" not in runtime:
        continue
    version = tuple(int(x) for x in re.findall(r"\d+", runtime.split("iOS")[-1]))
    for device in devices:
        name = device["name"]
        if not name.startswith("iPhone"):
            continue
        rank = preferred.index(name) if name in preferred else len(preferred)
        candidates.append((version, -rank, name, device["udid"]))
if not candidates:
    sys.exit("No iPhone simulator available")
candidates.sort(reverse=True)
version, _, name, udid = candidates[0]
print(f"Selected {name} (iOS {'.'.join(map(str, version))})", file=sys.stderr)
print(udid)
