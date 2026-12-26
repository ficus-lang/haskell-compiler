// entry.js (PG-6b): with index.html, the only file of the online page whose name stays from build to build (PG-7: the package
// list too has its build's name now). It names every other file by a name that has the hash of its contents, so a page is made of one build's files only.
// Hosts: serve these two with Cache-Control: no-cache; every other file may be cached for ever. firmiana-tools/pg/pg_hash.py
// writes this file from page/entry.js: the manifest, and before this the script for the theme, which index.html has in the sources.
/*THEME*/
(function () {
  var manifest = /*MANIFEST*/;
  var TRIED = "firmiana-playground-reload";

  // does the site serve another build than this page's by now?
  function updated() {
    return fetch("entry.js", { cache: "no-store" })
      .then(function (r) { return r.ok ? r.text() : ""; })
      .then(function (t) { var m = /"build": ?"([0-9a-f]+)"/.exec(t); return !!m && m[1] !== manifest.build; })
      .catch(function () { return false; });
  }

  function say() {
    var at = document.getElementById("page");
    if (!at) document.addEventListener("DOMContentLoaded", say);
    else at.innerHTML = '<p class="boot">A file of the playground did not load. Reload the page.</p>';
  }

  window.fmnEntry = {
    manifest: manifest,
    // the text of a failure; when the site has another build by now, that goes first
    explain: function (text) {
      return updated().then(function (yes) {
        return yes ? "The playground was updated after this page was opened: reload the page (your projects are saved in this browser).\n\n" + text : text;
      });
    },
    // a file did not load while the page started: the site was redeployed and the browser held an older entry.js. Get the new
    // one and reload, once for a build.
    lost: function () {
      try {
        if (sessionStorage.getItem(TRIED) === manifest.build) return say();
        sessionStorage.setItem(TRIED, manifest.build);
      } catch (e) { return say(); }
      Promise.all(["entry.js", location.href].map(function (u) { return fetch(u, { cache: "reload" }); }))
        .then(function () { location.reload(); }, say);
    },
  };

  // written here, in the head, so the style is there before the first paint; the scripts run in this order after the parse
  document.write('<link rel="stylesheet" href="' + manifest.css + '" onerror="fmnEntry.lost()">' +
    '<script defer src="' + manifest.editor + '" onerror="fmnEntry.lost()"><\/script>' +
    '<script defer src="' + manifest.page + '" onerror="fmnEntry.lost()"><\/script>' +
    '<script type="module" src="' + manifest.glue + '" onerror="fmnEntry.lost()"><\/script>');
})();
