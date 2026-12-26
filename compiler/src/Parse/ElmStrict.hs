-- Firmiana (fix/elm-strict): the Elm mode of the parser. A `.elm` module of a project (not an overlay module) is read as Elm
-- 0.19.3 reads it: every Firmiana syntax extension (members and `derive` in a `where` block, constraint `where` blocks, `[a]`
-- list types, negative literal patterns, underscores in and binary number literals, names with a leading underscore, dotted
-- import aliases, the layout after a multi-line string) is switched off at its own place, so that the parser takes Elm's
-- path there and reports Elm's own error. `extern` is gated apart (Parse.Module, its `fmn` flag).
--
-- The mode belongs to one parse: a bit of the parser's state (Parse.Primitives.Modes).
module Parse.ElmStrict
  ( withMode
  , isStrict
  , strict
  , firmianaOnly
  )
  where


import Parse.Primitives (Parser, Cursor)
import qualified Parse.Primitives as P



-- THE MODE


elmBit :: Word
elmBit =
  1


-- | run a parse in the Elm mode (True) or the Firmiana mode (False, the default)
withMode :: Bool -> Parser x a -> Parser x a
withMode elm parser =
  if not elm then parser else
  do  P.setModes elmBit
      parser


-- | is this parse in the Elm mode?
{-# INLINE isStrict #-}
isStrict :: P.Modes -> Bool
isStrict =
  P.hasMode elmBit



-- PARSERS


-- | the mode, consuming nothing
strict :: Parser x Bool
strict =
  P.isMode elmBit


-- | a Firmiana-only alternative: in the Elm mode it fails without consuming anything, so a surrounding `oneOf` goes on as
-- Elm's would (and reports Elm's error when nothing else matches)
firmianaOnly :: (Cursor -> x) -> Parser x a -> Parser x a
firmianaOnly toError (P.Parser parser) =
  P.Parser $ \fpc state@(P.State _ _ _ cur modes) ->
    if isStrict modes then P.eerr cur toError else parser fpc state
