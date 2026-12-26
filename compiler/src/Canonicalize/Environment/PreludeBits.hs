{-# OPTIONS_GHC -Wall #-}
{-# LANGUAGE BangPatterns #-}
module Canonicalize.Environment.PreludeBits
  ( addSoftImport
  , isSoft
  , withoutSoft
  , addOperators
  )
  where


-- Firmiana (BITOPS): a `.fmn` module sees the operators `&&&`, `|||`, `^^^`, `<<<`, `>>>` without an import, as if the
-- prelude had `import Bits exposing ((&&&), (|||), (^^^), (<<<), (>>>))`.  The import is soft, like the one of `Vector`
-- (Canonicalize.Environment.PreludeVector): the parser adds it with the zero region that no import in the source has,
-- only to a `.fmn` module whose text has one of the operators, and createInitialEnv applies it last (addOperators).  A
-- module `Bits` of the project or of a package wins: it cannot declare operators, so nothing is added from it.
--
-- A module that has an operator, or a `where` constraint for one of the attached functions behind them, also imports
-- `FmnOverlayBits` (nothing exposed): the functions that are those of `Int` in a build to JavaScript.
-- `.elm` modules never get either (they follow Elm 0.19.3).


import qualified Data.ByteString as B
import qualified Data.ByteString.Char8 as BC
import qualified Data.List as List
import qualified Data.Map.Strict as Map

import qualified AST.BitOps as BitOps
import qualified AST.Constraints as Constraints
import qualified AST.Prim.Module as Module
import qualified AST.Prim.Name as N
import qualified AST.Prim.Operator as Op
import qualified AST.Source as Src
import qualified Canonicalize.Environment as Env
import qualified Elm.Interface as I
import qualified Elm.ModuleName as ModuleName
import qualified Reporting.Annotation as A
import qualified String as S


bitsModule :: Module.Name
bitsModule = Module.fromString (S.fromChars "Bits")


intModule :: Module.Name
intModule = Module.fromString (S.fromChars "FmnOverlayBits")


operatorTexts :: [String]
operatorTexts =
  [ "&&&", "|||", "^^^", "<<<", ">>>" ]


-- | the soft imports are added when the source text has an operator (or the module has a `where` constraint on one of
-- the members) and the module is not one of the two itself
addSoftImport :: B.ByteString -> Src.Module -> Src.Module
addSoftImport source modul@(Src.Module name exports docs imports values unions aliases binops effects) =
  if isOwnModule name || not (hasOperator || any hasConstraint values)
  then modul
  else Src.Module name exports docs (imports ++ soft) values unions aliases binops effects
  where
    isOwnModule (Just (A.At _ n)) = n == bitsModule || n == intModule
    isOwnModule Nothing = False
    has text = BC.pack text `B.isInfixOf` source
    hasOperator = any has operatorTexts
    hasConstraint (A.At _ (Src.Value _ args _ _)) = any isBitsParameter args
    -- the hidden parameter of a constraint (AST.Constraints), however the source lays out its line
    isBitsParameter (A.At _ (Src.PAlias (A.At _ (Src.PVar var)) _)) =
      maybe False (BitOps.isMember . N.toChars . snd) (Constraints.splitMarker var)
    isBitsParameter _ = False
    soft =
      (if hasOperator then [ softImport bitsModule ] else []) ++ [ softImport intModule ]


softImport :: Module.Name -> Src.Import
softImport name =
  Src.Import (A.At A.zero name) Nothing (Src.Explicit [])


isSoft :: Src.Import -> Bool
isSoft (Src.Import (A.At region name) _ _) =
  region == A.zero && (name == bitsModule || name == intModule)


withoutSoft :: [Src.Import] -> [Src.Import]
withoutSoft = filter (not . isSoft)


-- | the operators after the imports: those of the module `Bits` added, unless one is there already
addOperators
  :: Map.Map Module.Name I.Interface
  -> Env.Exposed Op.Name Env.Binop
  -> Env.Exposed Op.Name Env.Binop
addOperators ifaces bs =
  case Map.lookup bitsModule ifaces of
    Just (I.Interface pkg _ _ _ binops) ->
      let
        !home = ModuleName.Canonical pkg bitsModule
        add table (op, I.Binop name annotation associativity precedence) =
          if isOurs op
            then Map.insertWith keep op (Env.Specific home (Env.Binop op home name annotation associativity precedence)) table
            else table
        keep _ old = old
        isOurs op = Op.toChars op `elem` operatorTexts
      in
      List.foldl' add bs (Map.toList binops)

    Nothing ->
      bs
