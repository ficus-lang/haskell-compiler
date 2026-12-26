{-# OPTIONS_GHC -Wall #-}
-- Firmiana (BITOPS): the bitwise operators `&&&`, `|||`, `^^^`, `<<<`, `>>>` of `.fmn` modules.
--
-- The operators are declared by the overlay module `Bits` (overlay/Bits.elm); each stands for a function of it that is
-- generic over an attached function (`and`, `or`, `xor`, `shiftLeftBy`, `shiftRightBy`; decision A3, as `+` uses `add`).
-- Canonicalize turns a use of one of them into a plain use of that function (Canonicalize.Expression), so the solver, the
-- specializer and the JavaScript elaboration see an ordinary call of a constrained function. This module has the names.
module AST.BitOps
  ( isBitsHome
  , operatorOf
  , memberNames
  , isMember
  , isShiftMember
  , intHome
  , intFunction
  )
  where


import qualified AST.Prim.Module as Module
import qualified AST.Prim.Name as N
import qualified Elm.ModuleName as ModuleName
import qualified Elm.Package as Pkg
import qualified String as S


-- | is this the module `Bits`? (Only a module of a kernel package, or the overlay's, can declare operators at all.)
isBitsHome :: ModuleName.Canonical -> Bool
isBitsHome (ModuleName.Canonical _ name) =
  Module.toChars name == "Bits"


-- | the operator that a function of the module `Bits` stands for, for the messages
operatorOf :: ModuleName.Canonical -> N.Name -> Maybe String
operatorOf home name =
  if not (isBitsHome home) then Nothing else
    lookup (N.toChars name)
      [ ("fmnAnd", "&&&"), ("fmnOr", "|||"), ("fmnXor", "^^^"), ("fmnShiftLeft", "<<<"), ("fmnShiftRight", ">>>") ]


-- | the attached functions behind the operators; `Int` (and `Int64`, its alias) has them as built-in ones
memberNames :: [String]
memberNames =
  [ "and", "or", "xor", "shiftLeftBy", "shiftRightBy" ]


isMember :: String -> Bool
isMember member =
  member `elem` memberNames


-- | a shift has the type `Int -> s -> s`, the others `s -> s -> s`
isShiftMember :: String -> Bool
isShiftMember member =
  member == "shiftLeftBy" || member == "shiftRightBy"


-- | the overlay module whose functions are the members of `Int` in a build to JavaScript (overlay/FmnOverlayBits.elm)
intHome :: ModuleName.Canonical
intHome =
  ModuleName.Canonical Pkg.dummyName (Module.fromString (S.fromChars "FmnOverlayBits"))


-- | the function of `intHome` that is the member of `Int`
intFunction :: String -> Maybe String
intFunction member =
  lookup member
    [ ("and", "fmnIntAnd"), ("or", "fmnIntOr"), ("xor", "fmnIntXor")
    , ("shiftLeftBy", "fmnIntShiftLeftBy"), ("shiftRightBy", "fmnIntShiftRightBy") ]
