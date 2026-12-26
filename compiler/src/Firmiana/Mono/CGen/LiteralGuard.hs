module Firmiana.Mono.CGen.LiteralGuard
  ( guardPieces
  )
  where

-- T5-E1: the C text of a string literal never holds `fmn_` or `FMN_`. The code generator decides which runtime pieces a
-- program needs, and refuses some programs (HTTP, Browser.Events without a page), by looking for such names in the C that it
-- wrote; a literal with the name in it (a program that writes C, as the compiler itself does) counted as a use. The literal
-- is split there into adjacent C strings ("fm" "n_..."), which C joins: the bytes are the same. An escape is never cut: the
-- split comes after `m` or `M`, and octal escapes have three digits.


-- | over the escaped pieces of the literal, one per byte (CText.cString): a loop with an accumulator, so that the port, where a String
-- is not a list, walks a list once and keeps no stack
guardPieces :: [String] -> [String]
guardPieces = go []
  where
    go acc pieces =
      case pieces of
        "f" : "m" : "n" : "_" : rest -> go ("_" : "n" : "m\" \"" : "f" : acc) rest
        "F" : "M" : "N" : "_" : rest -> go ("_" : "N" : "M\" \"" : "F" : acc) rest
        piece : rest -> go (piece : acc) rest
        [] -> reverse acc
