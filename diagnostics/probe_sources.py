#!/usr/bin/env python3
"""Live probe of Aidoku sources through the engine CLI. Prints compact, comparable results."""
import json, subprocess, sys, urllib.request, urllib.parse, urllib.error, http.cookiejar, os, base64, time

ENGINE = sys.argv[1]
WORK = os.path.abspath(sys.argv[2])
REPO = "https://aidoku-community.github.io/sources/index.min.json"
IDS = sys.argv[3:] or ["en.comix", "en.weebcentral", "multi.mangadex"]
UA = "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1"

# POYOMI_HOST_STDIO=1: serve the engine's host operations here, like the iOS app's SourceHost does —
# networking with a default iPhone user agent and a shared cookie jar, web views with headless Chromium.
HOST_MODE = bool(os.environ.get("POYOMI_HOST_STDIO"))
proc = subprocess.Popen([ENGINE], stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True, bufsize=1)
web = subprocess.Popen(["node", os.path.join(os.path.dirname(os.path.abspath(__file__)), "webview_host.js")],
                       stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True, bufsize=1) if HOST_MODE else None
jar = http.cookiejar.CookieJar()
opener = urllib.request.build_opener(urllib.request.HTTPCookieProcessor(jar))

def host_network(req):
    headers = dict(req.get("headers") or {})
    if not any(k.lower() == "user-agent" for k in headers): headers["User-Agent"] = UA
    body = base64.b64decode(req["body"]) if req.get("body") else None
    r = urllib.request.Request(req["url"], data=body, method=req.get("method", "GET"), headers=headers)
    try:
        resp = opener.open(r, timeout=min(30, max(1, req.get("timeout") or 25)))
        status, hdrs, data, final = resp.status, resp.headers, resp.read(), resp.geturl()
    except urllib.error.HTTPError as e:
        status, hdrs, data, final = e.code, e.headers, e.read(), req["url"]
    except Exception as e:
        return {"error": str(e)}
    if os.environ.get("POYOMI_TRACE"):
        print(f"[host-net] {req.get('method','GET')} {req['url'][:160]} -> {status} {hdrs.get('Content-Type')} {len(data)}B "
              f"x-enc={hdrs.get('x-enc')} body={data[:120]!r}", file=sys.stderr)
    return {"url": final, "status": status, "headers": {k: v for k, v in hdrs.items()}, "data": base64.b64encode(data).decode()}

def host_reply(req):
    op = req.get("operation", "")
    if op == "network": return host_network(req)
    if op.startswith("webview.") and web:
        web.stdin.write(json.dumps(req) + "\n"); web.stdin.flush()
        return json.loads(web.stdout.readline())
    return {"error": "Unknown source host operation"}

def call(req):
    t = time.time()
    proc.stdin.write(json.dumps(req) + "\n"); proc.stdin.flush()
    while True:
        out = json.loads(proc.stdout.readline())
        if "host" not in out: return out, time.time() - t
        proc.stdin.write(json.dumps(host_reply(out["host"])) + "\n"); proc.stdin.flush()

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
    res = out.get("result") or {}
    print(f"metadata ({dt:.1f}s): listings={short(listings)} baseUrl={res.get('baseUrl')} error={out.get('error')}")
    print("capabilities:", short(res.get("capabilities")))

    def page_summary(label, req):
        out, dt = call(req)
        if out.get("challenge"): print(f"  {label}: CHALLENGE reported at {out['challenge']}")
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
        out, dt = call({**base, "operation": "imageRequest", "url": cover})
        if "error" in out: print("  imageRequest ERROR", out["error"])
        else:
            r = out["result"]; print(f"  imageRequest ({dt:.2f}s): url={r['url']} headers={list(r['headers'])}")
            print("  fetch as the app does:", fetch(r["url"], r["headers"]))
    det, chs = None, []
    for candidate in browse[:4]:
        out, dt = call({**base, "operation": "details", "manga": candidate})
        if "error" in out: print(f"DETAILS {candidate.get('title')!r} ({dt:.1f}s): ERROR {out['error']}"); continue
        det = out["result"]; chs = det.get("chapters") or []
        print(f"  details {det.get('title')!r}: {len(chs)} chapters")
        if chs: break
    if det is None: continue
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
