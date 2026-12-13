module Ficus.Mono.CGen.LiteralGuard
  ( guardMarks
  )
  where

-- T5-E1: the C text of a string literal never holds `fic_` or `FIC_`. The code generator decides which runtime pieces a
-- program needs, and refuses some programs (HTTP, Browser.Events without a page), by looking for such names in the C that it
-- wrote; a literal with the name in it (a program that writes C, as the compiler itself does) counted as a use. The literal
-- is split there into adjacent C strings ("fi" "c_..."), which C joins: the bytes are the same. An escape is never cut: the
-- split comes after `i` or `I`, and octal escapes have three digits.


guardMarks :: String -> String
guardMarks text =
  case text of
    'f' : 'i' : 'c' : '_' : rest -> "fi\" \"c_" ++ guardMarks rest
    'F' : 'I' : 'C' : '_' : rest -> "FI\" \"C_" ++ guardMarks rest
    c : rest -> c : guardMarks rest
    [] -> []
