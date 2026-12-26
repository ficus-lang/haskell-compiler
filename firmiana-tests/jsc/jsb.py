"""jsc/jsb.py -- JS-b cases for jsc/run.py: Word64 as a BigInt, Int64 (an Int) and Bitwise64 exact on the 64 bit pattern, the
build reuse after a build to C, and the Word64 ports of E3 D5 (docs/JS-FEATURES-DESIGN.md section 3).

  jsb-word64     arithmetic, division by 0, shifts, popCount, conversions, fromString, comparisons, Debug.toString (JS = C)
  jsb-literals   Word64 literals around 2^53 and up to 2^63 - 1 (built from two halves above 2^53), complement for the top
  jsb-int64      Int64 / Bitwise64 bit operations and popCount within 2^53 (JS = C)
  jsb-reuse      (special) a build to C, then a build to JavaScript in the same project: the cached objects of the C build are
                 compiled again (Firmiana.BackendMark), the JavaScript build succeeds and prints what C prints
  jsb-ports      (special, JavaScript only) a Word64 port out and in under node: numbers up to 2^53 pass exactly, above 2^53 the
                 outgoing value throws and the incoming one fails with C's text "Expecting a WORD64 (...)"
"""
import json, os, shutil, subprocess, sys, tempfile

HERE = os.path.dirname(os.path.abspath(__file__))


def worker(imports, defs, items):
    return ("module Main exposing (main)\n\n" + "\n".join(imports) + "\n\n\n" + "\n\n".join(defs) + """

logAll : List String -> ()
logAll items =
    List.foldl (\\s acc -> let _ = Debug.log "r" s in acc) () items


main : Program () () ()
main =
    Platform.worker
        { init =
            \\_ ->
                let
                    _ =
                        logAll
""" + "\n".join("                            %s %s" % ("[" if i == 0 else ",", e) for i, e in enumerate(items)) + """
                            ]
                in
                ( (), Cmd.none )
        , update = \\_ m -> ( m, Cmd.none )
        , subscriptions = \\_ -> Sub.none
        }
""")


DEFS64 = [
    "big : Word64\nbig =\n    Word64.complement 0\n",
    "mid : Word64\nmid =\n    Word64.complement 6101065172474983724\n",
    "i : Int64\ni =\n    -123456789012345\n",
]
IMPORTS64 = ["import Int64 exposing (Int64)", "import Word64 exposing (Word64)", "import Bitwise64", "import Dict"]


def case_word64():
    items = [
        "Word64.toString big", "Word64.toString (big + 1)", "Word64.toString (mid * 3)", "Word64.toString (mid // 7)",
        "Word64.toString (modBy 1000 mid)", "Word64.toString (remainderBy 0 mid)", "Word64.toString (big // 0)",
        "Word64.toString (0 - mid)", "Word64.toString (negate mid)", "Word64.toString (abs mid)",
        "Word64.toString (Word64.shiftRightBy 3 mid)", "Word64.toString (Word64.shiftLeftBy 67 mid)",
        "Word64.toString (Word64.shiftRightBy -1 big)", "String.fromInt (Word64.popCount mid)", "String.fromInt (Word64.popCount big)",
        *["String.fromInt (Word64.%s %s)" % (f, v) for f in ("countLeadingZeros", "countTrailingZeros")
          for v in ("mid", "big", "(Word64.fromInt 0)", "(Word64.fromInt 1)", "(Word64.fromInt 4294967296)", "(Word64.shiftLeftBy 63 1)")],
        "String.fromInt (Word64.toInt (Word64.fromInt 12345))", "String.fromInt (Word64.toInt (Word64.fromInt -77))",
        "Word64.toString (Word64.fromInt -1)", "Word64.toString (Word64.and mid 65535)", "Word64.toString (Word64.or mid 1)",
        "Word64.toString (Word64.xor mid big)", "Word64.toString (mid ^ 3)", "Word64.toString (3 ^ 41)",
        "Debug.toString ( mid, [ big ], { w = Word64.minValue } )", "Debug.toString (Just Word64.maxValue)",
        "Debug.toString (Word64.fromString \"18446744073709551615\")", "Debug.toString (Word64.fromString \"18446744073709551616\")",
        "Debug.toString (Word64.fromString \"-1\")", "Debug.toString (Word64.fromString \"\")", "Debug.toString (Word64.fromString \"0012\")",
        "Debug.toString ( mid > big, mid == mid, compare mid big )", "Debug.toString ( big >= big, mid /= big, mid < 5 )",
        "Word64.toString (max mid 5)", "Word64.toString (min mid 5)",
        "Debug.toString (Dict.toList (Dict.fromList [ ( Word64.toString mid, mid ), ( \"a\", big ) ]))",
        "Debug.toString (List.sortWith Word64.compare [ big, 3, mid, 0 ])",
    ]
    return worker(IMPORTS64, DEFS64, items), None


def case_literals():
    vals = [0, 1, (1 << 53) - 1, 1 << 53, (1 << 53) + 1, (1 << 62) + 12345, (1 << 63) - 1, 4294967295, 4294967296, 9007199254740993]
    items = ["Word64.toString %d" % v for v in vals]
    items += ["Word64.toString (Word64.complement %d)" % v for v in (0, 1, (1 << 53) + 1)]
    items += ["Word64.toString (%d + 1)" % ((1 << 63) - 1), "Word64.toString (2 * %d + 1)" % ((1 << 63) - 1)]
    expected = [str(v) for v in vals] + [str((1 << 64) - 1 - v) for v in (0, 1, (1 << 53) + 1)] + [str(1 << 63), str((1 << 64) - 1)]
    return worker(IMPORTS64[1:2], [], items), ['r: "%s"' % e for e in expected]


def case_int64():
    items = [
        "String.fromInt (Int64.and i 255)", "String.fromInt (Int64.or i 255)", "String.fromInt (Int64.xor i -1)",
        "String.fromInt (Int64.shiftRightBy 4 i)", "String.fromInt (Int64.shiftLeftBy 9 i)", "String.fromInt (Int64.shiftLeftBy 64 i)",
        "String.fromInt (Int64.popCount i)", "String.fromInt (Int64.popCount -1)", "String.fromInt (Int64.popCount 0)",
        *["String.fromInt (Int64.%s %s)" % (f, v) for f in ("countLeadingZeros", "countTrailingZeros")
          for v in ("i", "-1", "0", "1", "4294967296", "9007199254740992", "-9007199254740992")],
        "String.fromInt (Int64.complement i)", "Int64.toString (i * 1000)", "Debug.toString (Int64.fromString \"-9007199254740992\")",
        "String.fromInt (Bitwise64.shiftRightZfBy 60 i)", "String.fromInt (Bitwise64.shiftRightZfBy 11 -1)",
        "String.fromInt (Bitwise64.and 9007199254740991 -4294967296)", "String.fromInt (Bitwise64.or 4294967296 1)",
        "String.fromInt (Bitwise64.xor -9007199254740992 9007199254740991)", "String.fromInt (Bitwise64.complement 0)",
        "String.fromInt (Bitwise64.shiftLeftBy 52 1)", "String.fromInt (Bitwise64.shiftRightBy 1 -9007199254740992)",
    ]
    return worker(IMPORTS64, DEFS64, items), None


def write_project(work, files):
    os.makedirs(os.path.join(work, "src"))
    for f, text in files.items():
        open(os.path.join(work, "src", f), "w").write(text)
    json.dump({"type": "application", "source-directories": ["src"], "elm-version": "0.19.3",
               "dependencies": {"direct": {"elm/core": "1.0.5", "elm/json": "1.1.3"}, "indirect": {}},
               "test-dependencies": {"direct": {}, "indirect": {}}}, open(os.path.join(work, "elm.json"), "w"))


def special_reuse(name, make, elm, home, tmp, keep):
    build_run = sys.modules["__main__"].build_run
    src, _ = case_word64()
    work = tempfile.mkdtemp(prefix="jsc-%s-" % name, dir=tmp)
    write_project(work, {"Main.fmn": src})
    cok, c = build_run(elm, home, work, "c")
    jok, js = build_run(elm, home, work, "js")
    if not cok: status, note = "C-REFUSED", c
    elif not jok: status, note = "JS-REFUSED", js
    elif js == c: status, note = "SAME", ""
    else: status, note = "DIFF", "the JavaScript build after the C build prints something else"
    if status == "SAME" and not keep: shutil.rmtree(work, ignore_errors=True)
    elif status != "SAME": note += " | kept: " + work
    return name, status, note


PORTS_SRC = """port module Main exposing (main)

import Word64 exposing (Word64)


port out : Word64 -> Cmd msg


port inp : (Word64 -> msg) -> Sub msg


port outList : List ( Word64, Int ) -> Cmd msg


main : Program () () Word64
main =
    Platform.worker
        { init = \\_ -> ( (), outList [ ( 7, 1 ), ( 9007199254740992, 2 ) ] )
        , update = \\w m -> ( m, if w == 1 then out (Word64.complement 0) else out (w * 2) )
        , subscriptions = \\_ -> inp identity
        }
"""

# incoming values are sent one by one; Elm's port check throws on a decode failure, and its message prints the error object as
# [object Object], so the driver patches that message to show the failure's text (the `a` of Json.Decode's Failure)
PORTS_DRIVER = """const fs = require('fs');
const code = fs.readFileSync(process.argv[2], 'utf8').replace("'`:\\\\n' + problem)", "'`: ' + JSON.stringify(problem && problem.a))");
const scope = {};
(function() { eval(code); }).call(scope);
const app = scope.Elm.Main.init();
const log = [];
app.ports.out.subscribe(v => log.push('out ' + typeof v + ' ' + v));
app.ports.outList.subscribe(v => log.push('outList ' + JSON.stringify(v)));
const ins = [21, 0, 4503599627370496, -1, 1.5, 'x', 9007199254740994, 1];
let k = 0;
const next = () => {
  if (k >= ins.length) { setTimeout(() => console.log(log.join('\\n')), 20); return; }
  const v = ins[k++];
  try { app.ports.inp.send(v); } catch (e) {
    log.push(e.message.startsWith('Firmiana:') ? 'error ' + e.message : 'inp ' + JSON.stringify(v) + ' refused: ' + e.message.split('`: ')[1]);
  }
  setTimeout(next, 5);
};
process.on('uncaughtException', e => { log.push('error ' + e.message); setTimeout(next, 5); });
next();
"""

PORTS_EXPECTED = """outList [[7,1],[9007199254740992,2]]
out number 42
out number 0
out number 9007199254740992
inp -1 refused: "Expecting a WORD64 (a whole number from 0 to 18446744073709551615)"
inp 1.5 refused: "Expecting a WORD64 (a whole number from 0 to 18446744073709551615)"
inp "x" refused: "Expecting a WORD64 (a whole number from 0 to 18446744073709551615)"
inp 9007199254740994 refused: "Expecting a WORD64 (a whole number from 0 to 18446744073709551615)"
error Firmiana: the Word64 18446744073709551615 is above 2^53, the largest whole number a JSON number holds exactly on JavaScript"""


def special_ports(name, make, elm, home, tmp, keep):
    work = tempfile.mkdtemp(prefix="jsc-%s-" % name, dir=tmp)
    write_project(work, {"Main.fmn": PORTS_SRC})
    env = dict(os.environ, FIRMIANA_HOME=home, ELM_HOME=home)
    p = subprocess.run([elm, "make", "src/Main.fmn", "--output=x.js"], cwd=work, env=env, capture_output=True, text=True)
    if p.returncode != 0:
        return name, "JS-REFUSED", (p.stdout + p.stderr)[-800:] + " | kept: " + work
    open(os.path.join(work, "drive.js"), "w").write(PORTS_DRIVER)
    r = subprocess.run(["node", "drive.js", "x.js"], cwd=work, capture_output=True, text=True, timeout=60)
    got = r.stdout.strip()
    if got == PORTS_EXPECTED:
        if not keep: shutil.rmtree(work, ignore_errors=True)
        return name, "SAME", ""
    return name, "DIFF", "got %r | kept: %s" % (got[-600:], work)


SPECIAL = {"jsb-reuse": special_reuse, "jsb-ports": special_ports}


def cases():
    return [("jsb-word64", case_word64), ("jsb-literals", case_literals), ("jsb-int64", case_int64),
            ("jsb-reuse", None), ("jsb-ports", None)]
