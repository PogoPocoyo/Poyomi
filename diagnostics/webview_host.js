#!/usr/bin/env node
// Serves the engine's `webview.*` host operations with headless Chromium, mirroring SourceHost.swift (WKWebView).
// Protocol: one JSON request per stdin line ({...engine host request}), one JSON reply per stdout line.
const readline = require('readline');
const { chromium } = require('playwright');

const UA = 'Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1';

(async () => {
  const proxy = process.env.HTTPS_PROXY || process.env.https_proxy;
  const browser = await chromium.launch({ proxy: proxy ? { server: proxy } : undefined });
  const context = await browser.newContext({ userAgent: UA, ignoreHTTPSErrors: true });
  const views = new Map();
  let nextID = 1000;

  async function handle(r) {
    const op = r.operation;
    if (op === 'webview.create') {
      const page = await context.newPage();
      page.on('pageerror', e => process.stderr.write(`[webview] page error: ${e.message}\n`));
      const id = ++nextID; views.set(id, page); return { id };
    }
    const page = views.get(r.view);
    if (!page) return { error: 'Source browser no longer exists' };
    switch (op) {
      case 'webview.destroy': await page.close(); views.delete(r.view); return {};
      case 'webview.load': {
        const headers = r.headers || {};
        await page.setExtraHTTPHeaders(headers);
        page.goto(r.url, { waitUntil: 'load', timeout: 30000 }).catch(e => process.stderr.write(`[webview] load: ${e.message}\n`));
        return {};
      }
      case 'webview.html': {
        // Like WKWebView.loadHTMLString(_:baseURL:): serve the HTML as the document at the base URL.
        const base = r.url || 'about:blank';
        const html = r.html || '';
        let served = false;
        await page.route(base, route => {
          if (served) return route.continue();
          served = true;
          return route.fulfill({ status: 200, contentType: 'text/html; charset=utf-8', body: html });
        });
        page.goto(base, { waitUntil: 'load', timeout: 30000 }).catch(e => process.stderr.write(`[webview] html: ${e.message}\n`));
        return {};
      }
      case 'webview.wait':
        try { await page.waitForLoadState('load', { timeout: 30000 }); return {}; }
        catch (e) { return { error: 'Source browser timed out' }; }
      case 'webview.eval':
        try { return { value: String(await page.evaluate(s => String((0, eval)(s)), r.script || '')) }; }
        catch (e) { return { error: e.message }; }
      case 'webview.evalAsync':
        try { return { value: String(await page.evaluate(async s => String(await (0, eval)(s)), r.script || '')) }; }
        catch (e) { return { error: e.message }; }
      case 'webview.script': await page.addInitScript(r.script || ''); return {};
      case 'webview.rules': return {};
      case 'webview.cookies': {
        const cookies = await context.cookies();
        return { cookies: cookies.map(c => ({ name: c.name, value: c.value, domain: c.domain, path: c.path,
          is_secure: c.secure, is_http_only: c.httpOnly, expires_date: c.expires > 0 ? Math.floor(c.expires) : null })) };
      }
      case 'webview.deleteCookie': await context.clearCookies({ name: r.name, domain: r.domain }); return {};
      default: return { error: 'Unsupported source browser operation' };
    }
  }

  const rl = readline.createInterface({ input: process.stdin });
  for await (const line of rl) {
    if (!line.trim()) continue;
    let reply;
    try { reply = await handle(JSON.parse(line)); } catch (e) { reply = { error: String(e && e.message || e) }; }
    process.stdout.write(JSON.stringify(reply) + '\n');
  }
  await browser.close();
})();
