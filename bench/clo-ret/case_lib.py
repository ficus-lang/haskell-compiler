#!/usr/bin/env python3
"""case_lib.py DIR: in DIR/src/Parse.fic and ParseLoop.fic (a copy of bench/morphic/common), write `Maybe.andThen` and `Maybe.map` of a
parser's result as `case`. What CR-4 of docs/notes/CLO-RET.md would do in the compiler; the note's figures for calc have this edit."""
import os, sys

MAP = ("Maybe.map (\\( j, x ) -> ( j, f x )) (parseFrom i s p))", "Just ( j, x ) ->\n                Just ( j, f x )")
THEN = ("Maybe.andThen (\\( j, x ) -> parseFrom j s (f x)) (parseFrom i s p))", "Just ( j, x ) ->\n                parseFrom j s (f x)")
PRE = ("Maybe.andThen (\\( j, _ ) -> parseFrom j s q) (parseFrom i s p))", "Just ( j, _ ) ->\n                parseFrom j s q")
POST = ("""            parseFrom i s p
                |> Maybe.andThen (\\( j, x ) -> Maybe.map (\\( k, _ ) -> ( k, x )) (parseFrom j s q))
""", """            case parseFrom i s p of
                Just ( j, x ) ->
                    case parseFrom j s q of
                        Just ( k, _ ) ->
                            Just ( k, x )

                        Nothing ->
                            Nothing

                Nothing ->
                    Nothing
""")


def edit(directory):
    for module in ("Parse", "ParseLoop"):
        path = os.path.join(directory, "src", module + ".fic")
        text = open(path).read()
        for old, alternative in (MAP, THEN, PRE):
            if text.count(old) != 1: sys.exit(path + ": expected once: " + old)
            text = text.replace(old, "\n        case parseFrom i s p of\n            " + alternative + "\n\n            Nothing ->\n                Nothing\n    )")
        if text.count(POST[0]) != 1: sys.exit(path + ": expected once: skipPost")
        open(path, "w").write(text.replace(*POST))


if __name__ == "__main__":
    edit(sys.argv[1])
