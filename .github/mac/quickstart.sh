#!/bin/bash
# MAC-1: quickstart.sh FIRMIANA -- docs/guide/01-quickstart.md, C and JavaScript, in a new directory with a new FIRMIANA_HOME.
set -euxo pipefail
F=$(cd "$(dirname "$1")" && pwd)/$(basename "$1")
HERE=$(cd "$(dirname "$0")" && pwd)
W=$(mktemp -d); trap 'rm -rf "$W"' EXIT
export FIRMIANA_HOME=$W/home
mkdir "$W/hello" && cd "$W/hello"
echo y | "$F" init
"$F" make src/Main.fmn --output=main.html
grep -q '<script' main.html
"$F" make src/Main.fmn --output=main.js
node --check main.js
# the program of the chapter's "Make a native executable"
awk '/^## Make a native executable/{s=1} s && /^```elm/{p=1;next} p && /^```/{exit} p' "$HERE/../../docs/guide/01-quickstart.md" > src/Hello.fmn
"$F" make src/Hello.fmn --output=hello
test "$(./hello)" = "Hello from Firmiana!"
test "$("$F" run src/Hello.fmn)" = "Hello from Firmiana!"
"$F" make src/Hello.fmn --output=hello.js
test "$(node -e 'const {Elm}=require("./hello.js"); Elm.Hello.init().ports.output.subscribe(s => console.log(s))' 2>/dev/null)" = "Hello from Firmiana!"
echo "quickstart: ok"
