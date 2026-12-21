# PG-7: WebKit, both decoder paths, the package list named by build (20 Dec 2026)

feat/pg7 from feat/pg6b ddf45ed6. No compiler change: elmficPG6B and PG-6b's stage 1 and WASM are reused.

**WebKit.** Playwright 1.66.1 (playwright-core in `page/test`), WebKit build 2413, which reports itself as 27.2. It is in
`~/.cache/ms-playwright`. It is the Ubuntu 24.04 build and needs ICU 74 and libjpeg.so.8, which no Fedora 45 repo has. The
user chose to unpack Ubuntu's `libicu74_74.2-1ubuntu3` and `libjpeg-turbo8_2.1.5-2ubuntu2` (SHA-256 checked against noble's
package index) into `webkit-2413/minibrowser-{wpe,gtk}/sys/lib`. A copy is kept in `ms-playwright/compat-libs`, and nothing is
system-wide. A new WebKit build needs this again.

`page/test/browsers.mjs` starts Chrome and Firefox with Puppeteer, as before, and WebKit with Playwright behind a thin
Puppeteer-like layer. WebKit's default context has a temporary profile: without one, Playwright's WebKit loses Cache Storage on
a reload (PG-5b "reload-no-fetch"). Seven suites use it with `--browsers chrome,firefox,webkit`. The default is still
chrome,firefox, so the gates need no WebKit.

Failures found and fixed:
- Cache Storage lost on a reload: test harness (profile, above).
- Screenshot timed out "waiting for fonts" while the scripts were held: harness (`PW_TEST_SCREENSHOT_NO_FONTS_READY`).
- `uploadFile` missing: adapter.
- Contrast 1.8 on the dark "Restore this snapshot" button: an engine difference. The button had no style, and WPE draws a
  light button face with dark-scheme text. It is now styled like the banner buttons (style.css).

WebKit has no `DecompressionStream("brotli")`, so it runs the bundled decoder. Safari 18.4+ on macOS has it: still untested.

**Decoder paths.** `?pgtest-decoder=bundled` (backend.mjs to the worker) makes unbrotli use the bundled decoder.
`pg_release_test.mjs --bundled-decoder` opens the page with it.

**Package list.** pg_hash.py writes `bundle/pkg/index-BUILD.json`, where BUILD is the list's `build` id (the hash of its
bundles), and the manifest in entry.js names it. Hosts: only index.html and entry.js need no-cache. The redeploy test now has
a host serving both builds (B's first). Two pages opened on A, one that had read the list and one that had not, search, Add
(A's list and bundles) and compile, and get no file of B. With B's files only, the refusal and reload message are as before.

**Results, final dist, all three browsers (checks/failures):** release 20/0 both ways (Firefox: native, then bundled),
redeploy 36/0, PG-5b 21/0, picker 16/0, store 13/0, theme 29/0 Chrome and 28/0 the others, page 13/0, history sim fine.

**dist** `results/pg7/dist` from a47ca3fc: 149 files, 7,225,484 bytes, plus dist-manifest.json.

**PG-7b (20 Dec).** Favicons (32, apple-touch 180; website 19d6d58), online and local; the local server sends image/png. They keep
their names in dist/, so index.html names nothing of a build; do not serve them as immutable. Built elmficPG7B and -self.
`local/style.css` now has PG-7's snapshot-button rule.
`pg_local_test.mjs` has no WebKit.
Unlocked run at 4cbed149, check against job pg7b: picker-local `in-project` failed in Chrome, Firefox and WebKit with both compilers (6; probably a reused work folder); theme `light-after-reload-under-dark` failed once (Firefox, self-hosted).
