"""ALIAS-1: the flags of every optimized compile of generated C that a script of this tree makes for the self-hosted compiler (e1build.py, winbuild.py): the output
equals JavaScript's (no contraction), no errno, and -fno-strict-aliasing. The Haskell twin with the reason: terminal/src/CcFlags.hs;
the shell build: firmiana-tools/pg/build_wasm.sh."""
GENERATED_C = ["-ffp-contract=off", "-fno-math-errno", "-fno-strict-aliasing"]
