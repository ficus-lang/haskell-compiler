"""FLAGS-DOC: the flags of Browser.document and Browser.application (and one Browser.element), against Elm 0.19.3 under jsdom. Used by run.py; one
case alone: run.py --elm BIN --only FlagsDocumentRecord.

A case is one program, made here: the kind (KINDS), the flags type (TYPES), how `main` reaches the browser program (direct; `doc = Browser.document`;
`app impl = Browser.document { .. }`), with or without ports. `init` shows the flags: in the page's text, by Debug.log and, with ports, on an
outgoing port. The program is built once by elm0193 and by Firmiana (JavaScript; WebAssembly, needs WASI_SDK_PATH; C --rc with ASan+UBSan) and started
with each value of its type's list, given as a page gives them (init's `flags`; natively FMN_FLAGS, FMN_NO_FLAGS):
  - values that Elm takes: the same trace (drive.mjs), the same Debug.log lines; natively the same lines, a frame drawn, 0 live objects;
  - values that Elm refuses: the program does not start, and the error has Elm's text;
  - VALUE_ABSENT: a Json.Decode.Value that no page gave: Elm passes JavaScript's undefined, Firmiana refuses (guide, 4.8)."""
import json, os, re, shutil, subprocess

HERE = os.path.dirname(os.path.abspath(__file__))
REPO = os.path.dirname(os.path.dirname(HERE))
WS = os.path.dirname(REPO)
DRIVE = os.path.join(REPO, "firmiana-tools", "dom", "drive.mjs")
CAP = [os.path.join(HERE, "..", "capped"), "--user", "--scope", "-q", "-p", "MemoryMax=4G", "-p", "MemorySwapMax=0", "timeout", "-k", "5", "300"]
SAN = ["-fsanitize=address,undefined", "-fno-sanitize-recover=undefined", "-g"]

ABSENT = object()            # the page gives no flags
VALUE_ABSENT = object()      # the same for a Json.Decode.Value: the one difference from Elm
NO_VALUE = "no flags were given, and Firmiana does not pass JavaScript's undefined into a Json.Value"

# name: (the type, how `show f` writes it, the values)
TYPES = {
    "Record": ("{ a : Int, b : String }", 'String.fromInt f.a ++ "," ++ f.b',
               [{"a": 5, "b": "h\u00e9 \U0001F600"}, {"a": "5", "b": "x"}, {"a": 5}, ABSENT]),
    "String": ("String", "f", ["one two", "", 5, ABSENT]),
    "Maybe": ("Maybe Int", 'Maybe.withDefault "nothing" (Maybe.map String.fromInt f)', [7, None, "x"]),
    "List": ("List String", 'String.fromInt (List.length f) ++ ":" ++ String.join "|" f', [["a", "b"], [], ["a", 1]]),
    "Value": ("Json.Decode.Value", "Json.Encode.encode 0 f", [{"a": [1, None], "b": "x"}, None, VALUE_ABSENT]),
    "Nested": ("{ p : { q : { n : Int, s : List Int }, t : Maybe String }, u : Bool, x : Float }",
               'String.fromInt f.p.q.n ++ String.join "," (List.map String.fromInt f.p.q.s) ++ Maybe.withDefault "-" f.p.t ++ (if f.u then "T" else "F") ++ String.fromFloat f.x',
               [{"p": {"q": {"n": 1, "s": [2, 3]}, "t": "t"}, "u": True, "x": 1.5}, {"p": {"q": {"n": 1, "s": [2, "3"]}, "t": None}, "u": True, "x": 1.5}]),
    "Empty": ("{}", 'always "empty" f', [{}, {"any": 1}, 5, ABSENT]),
    "Unit": ("()", 'always "unit" f', [None, {"any": 1}, ABSENT]),
}

KINDS = {"Document": "Browser.document", "Application": "Browser.application", "Element": "Browser.element"}
FORMS = ("Alias", "Wrapped", "Ports")

# case name: (kind, type, form)
CASES = {"Flags" + k + t: (k, t, "") for k in ("Document", "Application") for t in TYPES}
CASES.update({"Flags" + k + f: (k, "Record", f) for k in ("Document", "Application") for f in FORMS})
CASES["FlagsElementRecord"] = ("Element", "Record", "")


def source(name, kind, typ, form):
    ports, call = form == "Ports", KINDS[kind]
    fields = [("init", "\\f url _ -> start (\" \" ++ url.path) f" if kind == "Application" else "start \"\""),
              ("view", "\\m -> Html.div [] [ Html.text m ]" if kind == "Element" else "\\m -> { title = m, body = [ Html.text m ] }"),
              ("update", "update"), ("subscriptions", "\\_ -> " + ("back Got" if ports else "Sub.none"))]
    if kind == "Application": fields += [("onUrlRequest", "\\_ -> Got 1"), ("onUrlChange", "\\_ -> Got 2")]
    record = lambda fs: "        { " + "\n        , ".join("%s = %s" % f for f in fs) + "\n        }\n"
    helper, head = "", call
    if form == "Alias": helper, head = "program =\n    %s\n\n\n" % call, "program"
    if form == "Wrapped": helper, head = "program impl =\n    %s\n%s\n\n" % (call, record([(n, "impl." + n) for n, _ in fields])), "program"
    return ("%smodule %s exposing (main)\n\nimport Browser\nimport Browser.Navigation\nimport Html\nimport Json.Decode\nimport Json.Encode\nimport Url\n\n\n" % ("port " if ports else "", name)
            + ("port shown : String -> Cmd msg\n\n\nport back : (Int -> msg) -> Sub msg\n\n\n" if ports else "")
            + "type alias Flags =\n    %s\n\n\ntype Msg\n    = Got Int\n\n\n" % TYPES[typ][0]
            + "show : Flags -> String\nshow f =\n    %s\n\n\n" % TYPES[typ][1]
            + "start : String -> Flags -> ( String, Cmd Msg )\nstart end f =\n    let\n        s =\n            Debug.log \"flags\" (show f)\n    in\n    ( \"got \" ++ s ++ end, %s )\n\n\n" % ("shown s" if ports else "Cmd.none")
            + "update : Msg -> String -> ( String, Cmd Msg )\nupdate (Got n) m =\n    ( m ++ \" \" ++ String.fromInt n, %s )\n\n\n" % ("shown m" if ports else "Cmd.none")
            + helper + "main : Program Flags String Msg\nmain =\n    %s\n%s" % (head, record(fields)))


def sh(cmd, cwd, env=None):
    p = subprocess.run(CAP + cmd, cwd=cwd, env=env, capture_output=True)
    return p.returncode, p.stdout.decode("utf-8", "replace"), p.stderr.decode("utf-8", "replace")


def refusal(err):
    """the text of the error that init threw (or that the native program printed), without the stack"""
    m = re.search(r"(Problem with the flags given to your Elm program on initialization\.\n.*?)(\n    at |\Z)", err, re.S)
    return m.group(1).rstrip() if m else None


def driven(rc, out, err):
    """("ok", trace, Debug.log lines) or ("refused", text) or ("failed", output)"""
    lines = out.split("\n")
    trace = [l for l in lines if l.startswith('{"snaps"')]
    logs = [l for l in lines + err.split("\n") if l.startswith("flags: ")]
    if rc == 0 and trace: return ("ok", trace[0], logs)
    if refusal(err) is not None and not trace and not logs: return ("refused", refusal(err))
    return ("failed", "exit %d %s" % (rc, (out + err)[-700:]))


def run_case(name, elm, home, work, wasm):
    kind, typ, form = CASES[name]
    d = os.path.join(work, name)
    de, df = os.path.join(d, "elm"), os.path.join(d, "fmn")
    for p in (de, df):
        os.makedirs(os.path.join(p, "src"))
        shutil.copy(os.path.join(HERE, "browser", "elm.json"), p)
        with open(os.path.join(p, "src", name + ".elm"), "w") as f: f.write(source(name, kind, typ, form))
    env = dict(os.environ, ELM_HOME=home)
    src, node = "src/%s.elm" % name, ["node", "--max-old-space-size=2048", DRIVE]
    bad, legs = [], []
    rc, out, err = sh([os.path.join(WS, "bin", "elm0193"), "make", src, "--output=e.js"], de, env)
    if rc != 0: return False, "FAIL %s: elm0193 failed\n%s" % (name, (out + err)[-900:])
    rc, out, err = sh([elm, "make", src, "--output=j.js"], df, env)
    if rc != 0: bad.append("js make failed: " + (out + err)[-600:])
    else: legs.append(("js", ["elm", "j.js", name]))
    if wasm:
        rc, out, err = sh([elm, "make", src, "--output=out/x.mjs"], df, env)
        if rc != 0: bad.append("wasm make failed: " + (out + err)[-600:])
        else: legs.append(("wasm", ["wasm", "out/x.mjs", "out/x.wasm"]))
    rc, out, err = sh([elm, "make", src, "--output=xr.c", "--rc"], df, env)
    if rc == 0: rc, out, err = sh(["gcc", "-std=c99", "-ffp-contract=off", "-w", "-O1", "-DFMN_STATS", "-DFMN_NO_POOL"] + SAN + ["xr.c", "-o", "xr", "-lm"], df)
    native = rc == 0
    if not native: bad.append("--rc make failed: " + (out + err)[-600:])
    for i, value in enumerate(TYPES[typ][2]):
        absent = value is ABSENT or value is VALUE_ABSENT
        what = "no flags" if absent else "flags " + json.dumps(value)
        script = {"until": 200, "url": "https://example.com/page"}
        if not absent: script["flags"] = value
        if form == "Ports": script.update(outs=["shown"], sends=[[50, "back", 3]])
        path = os.path.join(d, "script%d.json" % i)
        with open(path, "w") as f: json.dump(script, f)
        want = driven(*sh(node + ["elm", "e.js", name, path], de))
        if want[0] == "failed": bad.append("%s: Elm: %s" % (what, want[1])); continue
        for leg, args in legs:
            got = driven(*sh(node + args + [path], df))
            if value is VALUE_ABSENT and leg != "js": good = got[0] == "refused" and NO_VALUE in got[1]
            else: good = got == want
            if not good: bad.append("%s, %s: %s\n--- elm: %s" % (leg, what, " ".join(map(str, got)), " ".join(map(str, want))))
        if native:
            renv = {k: v for k, v in os.environ.items() if k not in ("FMN_FLAGS", "FMN_FLAGS_FILE", "FMN_NO_FLAGS", "FMN_PORTS_IN")}
            renv.update(ASAN_OPTIONS="hard_rss_limit_mb=4096", FMN_TIME="0", FMN_DOM_TRACE="1")
            renv.update({"FMN_NO_FLAGS": "1"} if absent else {"FMN_FLAGS": json.dumps(value)})
            rc, out, err = sh([os.path.join(df, "xr")], df, renv)
            logs, frames = [l for l in out.split("\n") if l.startswith("flags: ")], len(re.findall(r"^dom frame ", err, re.M))
            if value is VALUE_ABSENT: good = rc == 1 and NO_VALUE in err and not logs and not frames
            elif want[0] == "refused": good = rc == 1 and want[1] in err and not logs and not frames
            else: good = rc == 0 and logs == want[2] and frames > 0 and " live 0 " in err and "runtime error" not in err
            if not good: bad.append("native, %s: exit %d %s\n--- elm: %s" % (what, rc, (out + err)[-500:], " ".join(map(str, want))))
    if bad: return False, "FAIL %s: %s" % (name, "\n  ".join(bad))
    return True, "ok   %s (%d values)" % (name, len(TYPES[typ][2]))
