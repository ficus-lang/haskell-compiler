module Canonicalize.Mode
  ( Mode(..)
  , elm
  )
  where


-- Firmiana (fix/elm-mode): what Canonicalize needs to know about the module it works on.
--
--   _fmn          the module is a `.fmn` file (Build.isFmnPath, the check that also gives Parse.Module its `fmn` flag).
--                 Firmiana-only rules hold only then: the built-in `List.List` (Canonicalize.Environment.BuiltinList) and
--                 the D10 case 2225 reject (Canonicalize.FmnConstraintArgs). A `.elm` module accepts and rejects what
--                 Elm 0.19.3 does.
--   _fmnPayloads  the ports may carry the Firmiana payload types (E3c: a `.fmn` module of a build to C; Canonicalize.FmnPayload)
--   _jsPayloads   (JS-b) the ports may carry `Word64` (a `.fmn` module of a build to JavaScript; E3 D5, Optimize.Port)
data Mode =
  Mode
    { _fmn :: !Bool
    , _fmnPayloads :: !Bool
    , _jsPayloads :: !Bool
    }


-- | A `.elm` module (and every module that has no file: packages, the REPL)
elm :: Mode
elm =
  Mode False False False
