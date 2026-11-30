module Canonicalize.Mode
  ( Mode(..)
  , elm
  )
  where


-- Ficus (fix/elm-mode): what Canonicalize needs to know about the module it works on.
--
--   _fic          the module is a `.fic` file (Build.isFicPath, the check that also gives Parse.Module its `fic` flag).
--                 Ficus-only rules hold only then: the built-in `List.List` (Canonicalize.Environment.BuiltinList) and
--                 the D10 case 2225 reject (Canonicalize.FicConstraintArgs). A `.elm` module accepts and rejects what
--                 Elm 0.19.3 does.
--   _ficPayloads  the ports may carry the Ficus payload types (E3c: a `.fic` module of a build to C; Canonicalize.FicPayload)
--   _jsPayloads   (JS-b) the ports may carry `Word64` (a `.fic` module of a build to JavaScript; E3 D5, Optimize.Port)
data Mode =
  Mode
    { _fic :: !Bool
    , _ficPayloads :: !Bool
    , _jsPayloads :: !Bool
    }


-- | A `.elm` module (and every module that has no file: packages, the REPL)
elm :: Mode
elm =
  Mode False False False
