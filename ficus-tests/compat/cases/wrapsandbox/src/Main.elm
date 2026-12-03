module Main exposing (main)

-- COMPAT-a A: Browser.sandbox reached through two functions with lets and captured arguments.

import Wrap


main =
    Wrap.counter ("count" ++ "er") { start = 1, step = \n -> n * 3, show = String.fromInt }
