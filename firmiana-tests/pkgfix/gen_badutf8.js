// writes expected/BadUtf8.out (rev 401): which decodings are Nothing comes from Elm (bin/elm0193 builds src/BadUtf8.fmn as Elm, with a
// probe module); the characters of a Just come from node's TextDecoder (WHATWG, rev 374), where Elm gives other characters.
//   ELM_HOME=<an elm home with elm/bytes> node firmiana-tests/pkgfix/gen_badutf8.js
const fs = require("fs"), path = require("path"), os = require("os"), cp = require("child_process");
const repo = path.resolve(__dirname, "..", ".."), elm = path.join(repo, "..", "bin", "elm0193");
const src = fs.readFileSync(path.join(__dirname, "src", "BadUtf8.fmn"), "utf8");
const probe = `module Probe exposing (main)

import BadUtf8 exposing (..)


flag : Maybe a -> String
flag m =
    if m == Nothing then
        "0"

    else
        "1"


-- not BadUtf8.decode: String.toList does not end on some strings Elm's decoder makes (a lone surrogate)
raw : Int -> Int -> List Int -> String
raw skip n xs =
    flag (D.decode (D.map2 (\\_ _ -> ()) (D.bytes skip) (D.string n)) (bytes xs))


quads : Int -> String
quads a =
    String.concat (List.concatMap (\\b -> List.concatMap (\\c -> List.map (\\d -> raw 0 4 [ a, b, c, d ]) alphabet) alphabet) alphabet)


main : Program () () Never
main =
    let
        _ =
            Debug.log "cases" (String.concat (List.map (\\( _, xs ) -> raw 0 (List.length xs) xs) cases))

        _ =
            Debug.log "prefixes" (String.concat (List.map (\\( _, ( skip, n ), xs ) -> raw skip n xs) prefixes))

        _ =
            List.map (\\a -> Debug.log "sweep" (quads a)) (List.reverse alphabet)

        _ =
            Debug.log "offset" (raw 0 2 [ 226, 130, 65 ] ++ raw 0 3 [ 255, 255 ])
    in
    Platform.worker { init = \\_ -> ( (), Cmd.none ), update = \\_ m -> ( m, Cmd.none ), subscriptions = \\_ -> Sub.none }
`.replace("import BadUtf8 exposing (..)", "import BadUtf8 exposing (..)\nimport Bytes.Decode as D");

const work = fs.mkdtempSync(path.join(os.tmpdir(), "badutf8-"));
fs.mkdirSync(path.join(work, "src"));
fs.copyFileSync(path.join(__dirname, "elm.json"), path.join(work, "elm.json"));
fs.writeFileSync(path.join(work, "src", "BadUtf8.elm"), src.replace("exposing (main)", "exposing (..)"));
fs.writeFileSync(path.join(work, "src", "Probe.elm"), probe);
cp.execFileSync(elm, ["make", "src/Probe.elm", "--output=probe.js"], { cwd: work, stdio: ["ignore", "ignore", "inherit"] });
const log = cp.execFileSync(process.execPath, ["-e", "require('./probe.js').Elm.Probe.init()"], { cwd: work, encoding: "utf8", stdio: ["ignore", "pipe", "ignore"] });
fs.rmSync(work, { recursive: true, force: true });
const elmFlags = (label) => Array.from(log.matchAll(new RegExp(`^${label}: "([01]*)"$`, "gm")), (m) => m[1]);

const td = new TextDecoder("utf-8", { ignoreBOM: true });
const cps = (bytes) => Array.from(td.decode(Uint8Array.from(bytes)), (c) => c.codePointAt(0));
const list = (s) => s.split(",").filter((x) => x.trim()).map(Number);
const just = (flag, bytes) => (flag === "1" ? `Just [${cps(bytes).join(",")}]` : "Nothing");
const out = [];
const cases = Array.from(src.matchAll(/\( "([^"]+)", \[([^\]]*)\] \)/g));
const prefixes = Array.from(src.matchAll(/\( "([^"]+)", \( (\d+), (\d+) \), \[([^\]]*)\] \)/g));
const [caseFlags] = elmFlags("cases"), [prefixFlags] = elmFlags("prefixes"), sweeps = elmFlags("sweep"), [ends] = elmFlags("offset");
if (caseFlags.length !== cases.length || prefixFlags.length !== prefixes.length || ends !== "10") throw new Error("probe and source disagree");
cases.forEach((m, i) => out.push(`${m[1]}: ${just(caseFlags[i], list(m[2]))}`));
prefixes.forEach((m, i) => out.push(`${m[1]}: ${just(prefixFlags[i], list(m[4]).slice(+m[2], +m[2] + +m[3]))}`));
const alphabet = JSON.parse(src.match(/alphabet =\n    (\[[^\]]*\])/)[1]);
if (sweeps.length !== alphabet.length) throw new Error("sweeps missing");
alphabet.forEach((a, i) => {
  let h = 0, k = 0;
  for (const b of alphabet) for (const c of alphabet) for (const d of alphabet) {
    for (const x of sweeps[i][k++] === "1" ? cps([a, b, c, d]) : [-1]) h = (((h * 31 + x) % 1000000007) + 1000000007) % 1000000007;
    h = (h * 31 + 7) % 1000000007;
  }
  out.push(`sweep ${a}: ${h}`);
});
// the read ends after the string's n bytes: Elm's overrun past them (which makes this decoder fail in Elm) is not copied (rev 401)
out.push(`offset: Just ([${cps([226, 130]).join(",")}],65)`);
out.push("short: Nothing");
fs.writeFileSync(path.join(__dirname, "expected", "BadUtf8.out"), out.join("\n") + "\n");
