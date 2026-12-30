"""COMPAT-FIX2: writes src/Main.elm: a program whose constants are large (Firmiana.Mono.InitSplit): 1200 records that are computed when
the program starts, a list of all of them, a Dict made from a literal of 1800 entries, constants that use one another."""

RECORDS, ENTRIES = 1200, 1800


def strings(xs): return "[ " + ", ".join('"%s"' % x for x in xs) + " ]"


out = ["""module Main exposing (main)

import Dict
import Html


mk name colors =
    { name = name, colors = List.map String.toUpper colors, d = Dict.fromList (List.indexedMap Tuple.pair colors) }


main =
    Html.text
        (String.join " "
            [ String.fromInt (List.length (List.concatMap .colors palettes))
            , String.fromInt (List.foldl (\\p h -> modBy 1000003 (h * 31 + String.length p.name + checksum (String.concat p.colors))) 7 palettes)
            , String.fromInt (Dict.size emoji)
            , String.fromInt (Dict.foldl (\\k e h -> modBy 1000003 (h * 31 + checksum (k ++ e.name ++ String.concat (e.tags ++ e.words)))) 7 emoji)
            , String.fromInt (List.sum (List.map .colors (List.take 3 (List.reverse palettes)) |> List.map List.length))
            , last
            ]
        )


checksum s =
    String.foldl (\\c h -> modBy 1000003 (h * 31 + Char.toCode c)) 7 s


last =
    first ++ String.fromInt (Dict.size emoji)


first =
    String.concat (List.map .name (List.take 2 palettes))
"""]
for i in range(RECORDS):
    out.append('p%d =\n    mk "palette %d" %s\n' % (i, i, strings("#%06x" % ((i * 997 + k * 65793) % 0xFFFFFF) for k in range(24))))
out.append("palettes =\n    [ " + ", ".join("p%d" % i for i in range(RECORDS)) + " ]\n")
out.append("emoji =\n    Dict.fromList\n        [ " + "\n        , ".join(
    '( "k%d", { name = "emoji %d", tags = %s, words = %s } )' % (i, i, strings(["t%d" % (i % 7), "u%d" % (i % 9)]), strings("w%d" % (i * 7 + k) for k in range(8)))
    for i in range(ENTRIES)) + "\n        ]\n")
open("src/Main.elm", "w").write("\n\n".join(out))
