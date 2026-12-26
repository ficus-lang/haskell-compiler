. firmiana-tests/listamb/q-env.sh
python3 firmiana-tests/a3b_identity.py --elm "$B" --ref "$W/bin/elmficH1" --elm-home "$H" --more > "$T/a3bid.txt" 2>&1; rc=$?
tail -1 "$T/a3bid.txt"; exit $rc
