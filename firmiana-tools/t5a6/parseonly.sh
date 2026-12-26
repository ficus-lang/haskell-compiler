#!/bin/sh
# T5-A6: parseonly.sh PRISTINE_ELM_HOME DEEPDIR WORK BIN...: least -K of the parser alone (a syntax error appended at the end
# of src/Main.elm stops the compile after parsing).
H=$1; D=$2; C=$3; shift 3
for c in add_chain-8000 let_flat-8000 case_int-8000 case_ctor-8000 if_chain-8000 paren_nest-3200 list_lit-40000 cons_chain-10000 type_long-3200 let_nest-3200; do
  rm -rf "$C"; mkdir -p "$C/h"; cp -r "$D/$c" "$C/p"; cp -r --reflink=auto "$H/0.19.3" "$C/h/"; printf '\n\nzz = (\n' >> "$C/p/src/Main.elm"; line="$c:"
  for b in "$@"; do
    for k in 256 512 1024 2048 4096 8192 16384; do
      rm -rf "$C/p/elm-stuff"; o=$(cd "$C/p" && ELM_HOME=$C/h GHCRTS="-K${k}k -M4g" timeout 100 "$b" make src/Main.elm --output=x.js 2>&1); rc=$?
      case $o in *"stack overflow"*|*"Stack space overflow"*) ;; *) break;; esac
    done
    line="$line $(basename "$b")=${k}k(rc=$rc)"
  done
  echo "$line"
done
rm -rf "$C"
