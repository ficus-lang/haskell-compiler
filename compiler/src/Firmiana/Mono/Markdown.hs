module Firmiana.Mono.Markdown
  ( refusal
  )
  where


import qualified Data.List as List


-- ERR-1 (packages request 10, rev 409): elm-explorations/markdown is a JavaScript library behind a kernel module: it works in
-- JavaScript output only. A build to C or WASM that reaches one of its kernels gets this report instead of the missing kernel's.
refusal :: [String] -> Maybe String
refusal msgs
  | any ("Elm.Kernel.Markdown." `List.isInfixOf`) msgs =
      Just $ "@@ MARKDOWN WITHOUT JAVASCRIPT\n"
        ++ "This program uses elm-explorations/markdown, which is a JavaScript library: it works in JavaScript output only\n"
        ++ "(--output=main.js), not in C, native executables or WASM.\n"
        ++ "\n"
        ++ "dillonkearns/elm-markdown is written in Elm and builds for every target."
  | otherwise = Nothing
