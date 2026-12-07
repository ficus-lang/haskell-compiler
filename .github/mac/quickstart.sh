#!/bin/bash
# MAC-1: quickstart.sh FICUS -- docs/guide/01-quickstart.md, C and JavaScript, in a new directory with a new FICUS_HOME.
set -euxo pipefail
F=$(cd "$(dirname "$1")" && pwd)/$(basename "$1")
HERE=$(cd "$(dirname "$0")" && pwd)
W=$(mktemp -d); trap 'rm -rf "$W"' EXIT
export FICUS_HOME=$W/home
mkdir "$W/hello" && cd "$W/hello"
echo y | "$F" init
"$F" make src/Main.fic --output=main.html
grep -q '<script' main.html
"$F" make src/Main.fic --output=main.js
node --check main.js
# the program of the chapter's "Make a native executable"
awk '/^## Make a native executable/{s=1} s && /^```elm/{p=1;next} p && /^```/{exit} p' "$HERE/../../docs/guide/01-quickstart.md" > src/Hello.fic
"$F" make src/Hello.fic --output=hello
test "$(./hello)" = "Hello from Ficus!"
test "$("$F" run src/Hello.fic)" = "Hello from Ficus!"
"$F" make src/Hello.fic --output=hello.js
test "$(node -e 'const {Elm}=require("./hello.js"); Elm.Hello.init().ports.output.subscribe(s => console.log(s))' 2>/dev/null)" = "Hello from Ficus!"
echo "quickstart: ok"
