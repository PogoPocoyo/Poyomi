#!/usr/bin/env python3
"""Live probe of Aidoku sources through the engine CLI. Prints compact, comparable results."""
import json, subprocess, sys, urllib.request, urllib.parse, os, base64, time

ENGINE = sys.argv[1]
WORK = os.path.abspath(sys.argv[2])
REPO = "https://aidoku-community.github.io/sources/index.min.json"
IDS = sys.argv[3:] or ["en.comix", "en.weebcentral", "multi.mangadex"]
UA = "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1"

proc = subprocess.Popen([ENGINE], stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True, bufsize=1)

def call(req):
    t = time.time()
    proc.stdin.write(json.dumps(req) + "\n"); proc.stdin.flush()
    out = json.loads(proc.stdout.readline())
    return out, time.time() - t

def short(v, n=300):
    s = json.dumps(v, ensure_ascii=False); return s if len(s) <= n else s[:n] + "…"

def fetch(url, headers=None):
    r = urllib.request.Request(url, headers={"User-Agent": UA, **(headers or {})})
    try:
        with urllib.request.urlopen(r, timeout=25) as resp:
            body = resp.read(); return resp.status, resp.headers.get("Content-Type"), len(body), body[:16]
    except urllib.error.HTTPError as e:
        return e.code, e.headers.get("Content-Type"), 0, b""
    except Exception as e:
        return None, str(e)[:80], 0, b""

index = json.loads(urllib.request.urlopen(urllib.request.Request(REPO, headers={"User-Agent": UA}), timeout=30).read())
entries = {s["id"]: s for s in index["sources"]}

for sid in IDS:
    print(f"\n==================== {sid} ====================")
    e = entries[sid]; print("index:", short({k: e.get(k) for k in ("version", "baseURL", "minAppVersion")}))
    pkg = os.path.join(WORK, sid + ".aix"); d = os.path.join(WORK, sid)
    urllib.request.urlretrieve(urllib.parse.urljoin(REPO, e["downloadURL"]), pkg)
    out, _ = call({"op": "install", "directory": d, "packagePath": pkg, "sourceID": sid})
    print("install:", "ok" if "result" in out else out)
    meta = json.load(open(os.path.join(d, "source.json")))
    print("source.json keys:", list(meta.keys()), "| static listings:", short(meta.get("listings")), "| config:", short(meta.get("config")))
    exports = subprocess.run(["python3", os.path.join(os.path.dirname(__file__), "wasm_exports.py"), os.path.join(d, "main.wasm")], capture_output=True, text=True).stdout.strip()
    print("wasm exports:", exports)
    base = {"op": "run", "directory": d}
    out, dt = call({**base, "operation": "metadata"})
    listings = (out.get("result") or {}).get("listings") or []
    print(f"metadata ({dt:.1f}s): listings={short(listings)} error={out.get('error')}")

    def page_summary(label, req):
        out, dt = call(req)
        if "error" in out: print(f"  {label} ({dt:.1f}s): ERROR {out['error']}"); return []
        r = out["result"]; ents = r.get("entries", [])
        covers = sum(1 for m in ents if m.get("cover"))
        print(f"  {label} ({dt:.1f}s): {len(ents)} entries, {covers} with cover, has_next={r.get('has_next_page')}")
        if ents: print("    first:", short({k: ents[0].get(k) for k in ("key", "title", "cover", "url")}))
        return ents

    print("BROWSE:")
    browse = page_summary("search(query='') p1", {**base, "operation": "search", "query": "", "page": 1})
    page_summary("search(query='') p2", {**base, "operation": "search", "query": "", "page": 2})
    page_summary("list(no listing → engine default)", {**base, "operation": "list", "page": 1})
    page_summary("list(fabricated 'popular')", {**base, "operation": "list", "page": 1, "listing": {"id": "popular", "name": "Popular"}})
    for l in listings[:4]:
        page_summary(f"list({l.get('id')!r})", {**base, "operation": "list", "page": 1, "listing": l})
    page_summary("search('one')", {**base, "operation": "search", "query": "one", "page": 1})

    sample = browse[:1]
    if not sample: print("  no entries to continue with"); continue
    manga = sample[0]
    cover = manga.get("cover")
    if cover:
        print("COVER:", cover)
        print("  direct, no referer:", fetch(cover))
        print("  direct, referer base:", fetch(cover, {"Referer": (e.get("baseURL") or "").rstrip("/") + "/"}))
        out, dt = call({**base, "operation": "image", "kind": "cover", "url": cover})
        print(f"  engine image op ({dt:.1f}s):", out.get("error") or {"mime": out["result"]["mime"], "bytes": len(base64.b64decode(out["result"]["data"]))})
    out, dt = call({**base, "operation": "details", "manga": manga})
    if "error" in out: print(f"DETAILS ({dt:.1f}s): ERROR {out['error']}"); continue
    det = out["result"]; chs = det.get("chapters") or []
    print(f"DETAILS ({dt:.1f}s): title={det.get('title')!r} cover={det.get('cover')!r} status={det.get('status')} viewer={det.get('viewer')} chapters={len(chs)}")
    if chs: print("  first chapter:", short(chs[0])); print("  last chapter:", short(chs[-1]))
    for ch in chs[:3]:
        out, dt = call({**base, "operation": "pages", "manga": {k: v for k, v in det.items() if k != "chapters"}, "chapter": ch})
        if "error" in out: print(f"PAGES {ch.get('key')} ({dt:.1f}s): ERROR {out['error']}"); continue
        pages = out["result"]; print(f"PAGES {ch.get('key')} ({dt:.1f}s): {len(pages)} pages; first={short(pages[:1])}")
        if pages:
            p = pages[0]; req = {**base, "operation": "image", "kind": "page", **{k: p[k] for k in ("url", "context", "imageId", "zip", "path") if k in p}}
            out, dt = call(req)
            print(f"  page image ({dt:.1f}s):", out.get("error") or {"mime": out["result"]["mime"], "bytes": len(base64.b64decode(out["result"]["data"]))})
            break
proc.stdin.close()
