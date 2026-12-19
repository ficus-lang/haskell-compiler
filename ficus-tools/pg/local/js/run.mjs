// run.mjs (PG-2): runs a compiled program in the page's <iframe sandbox="allow-scripts"> (no allow-same-origin: the program
// gets an opaque origin, so it cannot reach the page, its storage or its cookies). The frame's document is srcdoc: a small
// harness, the program's JS, then init of the first module that has one (Elm.Main for src/Main.*). The harness reports to the
// page with postMessage only: {pg:"output", text} (the frame's text, after each change), {pg:"error", message} (an uncaught
// error) and {pg:"console", text} (console.log and Debug.log).

const HARNESS = `
(function () {
  var post = function (m) { m.pg = m.pg || "output"; parent.postMessage(m, "*"); };
  window.addEventListener("error", function (e) { post({ pg: "error", message: String(e.error && e.error.stack || e.message) }); });
  window.addEventListener("unhandledrejection", function (e) { post({ pg: "error", message: String(e.reason && e.reason.stack || e.reason) }); });
  ["log", "info", "warn", "error"].forEach(function (k) {
    var f = console[k];
    console[k] = function () {
      var text = Array.prototype.map.call(arguments, String).join(" ");
      if (!/^Compiled in DEV mode/.test(text)) post({ pg: "console", text: text });   // Elm's notice for every program without --optimize
      return f.apply(console, arguments);
    };
  });
  var timer = 0, send = function () { timer = 0; post({ pg: "output", text: document.body ? document.body.innerText : "" }); };
  new MutationObserver(function () { if (!timer) timer = setTimeout(send, 20); })
    .observe(document.documentElement, { subtree: true, childList: true, characterData: true });
  window.__pgStart = function () {
    var find = function (o) { if (!o) return null; if (typeof o.init === "function") return o; for (var k in o) { var f = find(o[k]); if (f) return f; } return null; };
    var m = find(window.Elm);
    if (!m) throw new Error("the program has no module with init");
    m.init({ node: document.getElementById("app") });
    send();
  };
})();`;

let runs = 0;

export function run(frame, js) {
  const safe = js.replace(/<\/(script)/gi, "<\\/$1");
  frame.srcdoc = `<!DOCTYPE html><html><head><meta charset="utf-8"><!-- run ${++runs} -->
<style>body{font-family:system-ui,sans-serif;margin:12px}</style></head><body><div id="app"></div>
<script>${HARNESS}</script>
<script>${safe}</script>
<script>__pgStart();</script></body></html>`;
}
