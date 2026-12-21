// browsers.mjs (PG-7): starts a browser for the online page's tests. chrome and firefox: puppeteer-core with the system's
// browsers, as before. webkit: Playwright's WebKit build (playwright-core, `npx playwright-core install webkit`, in
// ~/.cache/ms-playwright), seen through a thin layer that gives it the part of Puppeteer's API that the tests use, so the
// tests stay as they were. Fedora lacks two of its libraries (ICU 74, libjpeg.so.8): docs/notes/PG-7.md says where they go.
//   const b = await startBrowser(name, { headless, args, userDataDir, extraPrefsFirefox, colorScheme, downloadDir })
// colorScheme ("light" | "dark") and downloadDir (downloads saved there under their own names) are for webkit only.
// As in Puppeteer, the default context has a profile on disk (a temporary one without userDataDir: Playwright's WebKit keeps
// no Cache Storage over a reload in a context without one) and createBrowserContext() gives one that keeps nothing.
import { execFileSync } from "node:child_process";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import puppeteer from "puppeteer-core";

const exe = { chrome: "/usr/bin/google-chrome", firefox: "/usr/bin/firefox" };

export async function startBrowser(name, opts = {}) {
  if (name !== "webkit") {
    const { colorScheme, downloadDir, ...rest } = opts;
    return puppeteer.launch({ browser: name, executablePath: exe[name], headless: true, ...rest });
  }
  // the libraries are checked at the start anyway; Playwright's own check knows only Ubuntu's package names
  process.env.PLAYWRIGHT_SKIP_VALIDATE_HOST_REQUIREMENTS = "1";
  // a screenshot does not wait for the fonts, as in Puppeteer (the theme test takes one while the page's scripts are held)
  process.env.PW_TEST_SCREENSHOT_NO_FONTS_READY = "1";
  const { webkit } = await import("playwright-core");
  const temp = opts.userDataDir ? null : fs.mkdtempSync(path.join(os.tmpdir(), "pw-webkit-"));
  const o = { ...opts, userDataDir: opts.userDataDir || temp };
  const ctx = await webkit.launchPersistentContext(o.userDataDir, { headless: true, ...contextOptions(o) });
  return new WkBrowser(webkit, ctx, o, temp);
}
const contextOptions = (o) => ({ colorScheme: o.colorScheme || "light", acceptDownloads: true });

const wrapped = new WeakMap();   // one wrapper for each Playwright page or frame, so that === holds as in Puppeteer
const wrap = (x, make) => { if (!x) return x; if (!wrapped.has(x)) wrapped.set(x, make(x)); return wrapped.get(x); };

// fn(...args) in the page: Playwright passes one argument, so the function travels as text
function call(target, fn, args) {
  if (typeof fn === "string" || args.length <= 1) return target.evaluate(fn, args[0]);
  return target.evaluate((p) => (0, eval)("(" + p.f + ")")(...p.a), { f: fn.toString(), a: args });
}

class WkBrowser {
  constructor(webkit, ctx, opts, temp) { this.webkit = webkit; this.ctx = ctx; this.opts = opts; this.temp = temp; this.other = null; }
  async version() {
    if (!this.other) this.other = await this.webkit.launch({ headless: true });
    return "WebKit/" + this.other.version();
  }
  async newPage() { return wkPage(await this.ctx.newPage(), this.opts); }
  async pages() { return this.ctx.pages().map((p) => wkPage(p, this.opts)); }
  async createBrowserContext() {   // a second WebKit, started once, for contexts that keep nothing
    if (!this.other) this.other = await this.webkit.launch({ headless: true });
    const c = await this.other.newContext(contextOptions(this.opts));
    const opts = this.opts;
    return { newPage: async () => wkPage(await c.newPage(), opts), close: () => c.close(), pages: async () => c.pages().map((p) => wkPage(p, opts)) };
  }
  async close() {
    await this.ctx.close().catch(() => {});
    if (this.other) await this.other.close().catch(() => {});
    if (this.temp) fs.rmSync(this.temp, { recursive: true, force: true });
  }
  // the browser's processes, found by the profile folder (only a profile's browser is killed by the tests)
  process() {
    const dir = this.opts.userDataDir;
    const pids = () => { try { return execFileSync("pgrep", ["-f", "--", "user-data-dir=" + path.resolve(dir)]).toString().trim().split("\n").filter(Boolean).map(Number); } catch (e) { return []; } };
    return {
      kill(sig) { for (const p of pids()) try { process.kill(p, sig); } catch (e) { /* gone */ } },
      once(ev, cb) {
        const t = setInterval(() => { if (!pids().length) { clearInterval(t); cb(); } }, 100);
      },
    };
  }
}

function wkHandle(h) {
  return wrap(h, () => new Proxy(h, { get(t, k) {
    if (k === "uploadFile") return (...files) => t.setInputFiles(files);
    if (k === "evaluate") return (fn, ...a) => call(t, fn, a);
    const v = t[k]; return typeof v === "function" ? v.bind(t) : v;
  } }));
}

function wkFrame(f) {
  return wrap(f, () => new Proxy(f, { get(t, k) {
    if (k === "evaluate") return (fn, ...a) => call(t, fn, a);
    const v = t[k]; return typeof v === "function" ? v.bind(t) : v;
  } }));
}

function wkPage(page, opts) {
  return wrap(page, () => {
    if (opts.downloadDir) page.on("download", (d) => d.saveAs(path.join(opts.downloadDir, d.suggestedFilename())).catch(() => {}));
    let intercept = false;
    const onRequest = [];
    const own = {
      evaluate: (fn, ...a) => call(page, fn, a),
      $: async (sel) => wkHandle(await page.$(sel)),
      $eval: (sel, fn, ...a) => a.length <= 1 ? page.$eval(sel, fn, a[0])
        : page.$eval(sel, (e, p) => (0, eval)("(" + p.f + ")")(e, ...p.a), { f: fn.toString(), a }),
      select: (sel, ...values) => page.selectOption(sel, values),
      setViewport: ({ width, height }) => page.setViewportSize({ width, height }),
      goto: (url, o = {}) => page.goto(url, { ...o, waitUntil: /^networkidle/.test(o.waitUntil || "") ? "networkidle" : o.waitUntil }),
      waitForSelector: (sel, o = {}) => page.waitForSelector(sel, { timeout: o.timeout, state: o.visible ? "visible" : o.hidden ? "hidden" : "attached" }),
      evaluateOnNewDocument: (fn, ...a) => page.addInitScript(fn, a[0]),
      emulateMediaFeatures: (fs) => page.emulateMedia({ colorScheme: (fs.find((f) => f.name === "prefers-color-scheme") || {}).value || null }),
      setRequestInterception: async (on) => {
        if (on && !intercept) await page.route("**/*", (route, req) => {
          const r = { url: () => req.url(), continue: () => route.continue(), abort: () => route.abort() };
          for (const h of onRequest) h(r);
        });
        intercept = on;
      },
      on: (ev, h) => { if (ev === "request" && intercept) onRequest.push(h); else page.on(ev, h); },
      mainFrame: () => wkFrame(page.mainFrame()),
      frames: () => page.frames().map(wkFrame),
      createCDPSession: () => { throw new Error("webkit: no CDP"); },
    };
    return new Proxy(page, { get(t, k) {
      if (Object.hasOwn(own, k)) return own[k];
      const v = t[k]; return typeof v === "function" ? v.bind(t) : v;
    } });
  });
}
