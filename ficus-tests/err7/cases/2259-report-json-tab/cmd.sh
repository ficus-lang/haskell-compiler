# elm/compiler#2259: --report=json for the NO TABS error is JSON
printf '\t' > src/Main.elm
"$ELM" make src/Main.elm --output=m.js --report=json 2> err.txt > /dev/null; echo "exit $?"
python3 -c 'import json; json.load(open("err.txt")); print("valid JSON")'
cat err.txt; echo
