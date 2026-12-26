module FirmianaTest.Monochrome exposing (formatEquality)

-- TEST-1: copied from node-test-runner 0.19.1-revision12 (elm/src/Test/Reporter/Console/Format/Monochrome.elm), BSD-3-Clause, overlay/test/LICENSE;
-- only the module names are changed, so that `fmn test` prints failures as elm-test does.

import FirmianaTest.Highlightable as Highlightable exposing (Highlightable)


formatEquality : List (Highlightable String) -> List (Highlightable String) -> ( String, String )
formatEquality highlightedExpected highlightedActual =
    let
        ( formattedExpected, expectedIndicators ) =
            highlightedExpected
                |> List.map (fromHighlightable "▲")
                |> List.unzip

        ( formattedActual, actualIndicators ) =
            highlightedActual
                |> List.map (fromHighlightable "▼")
                |> List.unzip

        combinedExpected =
            String.join "\n"
                [ String.join "" formattedExpected
                , String.join "" expectedIndicators
                ]

        combinedActual =
            String.join "\n"
                [ String.join "" actualIndicators
                , String.join "" formattedActual
                ]
    in
    ( combinedExpected, combinedActual )


fromHighlightable : String -> Highlightable String -> ( String, String )
fromHighlightable indicator =
    Highlightable.resolve
        { fromHighlighted = \char -> ( char, indicator )
        , fromPlain = \char -> ( char, " " )
        }
