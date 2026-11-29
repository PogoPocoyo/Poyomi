#!/usr/bin/env python3
"""List exported function names from a wasm module (minimal parser)."""
import sys
data = open(sys.argv[1], "rb").read(); pos = 8
def leb(p):
    r = s = 0
    while True:
        b = data[p]; p += 1; r |= (b & 0x7f) << s; s += 7
        if b < 0x80: return r, p
names = []
while pos < len(data):
    sid = data[pos]; size, pos = leb(pos + 1); end = pos + size
    if sid == 7:
        n, p = leb(pos)
        for _ in range(n):
            ln, p = leb(p); name = data[p:p + ln].decode(); p += ln; kind = data[p]; _, p = leb(p + 1)
            if kind == 0: names.append(name)
    pos = end
print(" ".join(sorted(names)))
