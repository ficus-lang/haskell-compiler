{-# OPTIONS_GHC -Wall #-}
{-# LANGUAGE PatternGuards #-}
module Ficus.JsElab.Facts
  ( fact
  , softTrouble
  , recordGlobal
  , recordUse
  , recordSubst
  , EqF(..)
  , eqTypeIn
  )
  where


-- Ficus.JsElab: the facts for the whole program check of Ficus.JsEqCheck.


import Control.Monad.State.Strict (modify')
import qualified Data.Map as Map
import qualified Data.Maybe as Maybe
import qualified Data.Set as Set
import qualified AST.Canonical as Can
import qualified AST.Constraints as Constraints
import qualified AST.Members as Members
import qualified AST.Selectors as Selectors
import qualified AST.Prim.Name as N
import qualified Elm.ModuleName as ModuleName
import qualified Ficus.JsEqCheck as EqCheck
import qualified Type.Readout as R

import Ficus.JsElab.Base (Env(..), St(..), M)
import qualified Ficus.JsElab.Needs as Needs
import Ficus.JsElab.Types (hasMember, typeText, substT)



-- EQUALITY (JS-d3, scope 5)


-- | a fact of the `eq` check (Ficus.JsEqCheck)
fact :: EqCheck.Fact -> M ()
fact f =
  modify' (\st -> st { _eqFacts = f : _eqFacts st })


-- | a let definition that compares at its own variable `n`: tried at its instances (letCopies), not refused
softTrouble :: Env -> String -> M ()
softTrouble env n =
  modify' (\st -> st { _troubles = _troubles st + 1, _needs = Needs.both (_needs st) generalized })
  where
    generalized = Needs.copying (Map.findWithDefault Set.empty n (_generalizedBy env))


-- | the facts of a use of a top level function (not `==` itself, whose facts are eqHead's)
recordGlobal :: Env -> ModuleName.Canonical -> N.Name -> Can.Type -> Maybe R.TType -> M ()
recordGlobal env home name t inst
  | Selectors.isAttachedHome home = return ()
  | home == ModuleName.basics && N.toChars name `elem` ["eq", "neq"] = return ()
  | otherwise = recordUse env (Members.homeChars home ++ "." ++ N.toChars name) (R.canToTType (maybe t fst (Constraints.unwrap t))) inst


-- | the facts of a use of the function `callee` (its scheme, the instance of the use): `Reach` for a variable it gives a
-- type with its own `eq`, `Flow` for a variable of the enclosing definition (or of a let definition) it passes on
recordUse :: Env -> String -> R.TType -> Maybe R.TType -> M ()
recordUse env callee scheme inst =
  case inst >>= \i -> either (const Nothing) Just (R.matchT scheme i) of
    Nothing -> return ()
    Just s -> recordSubst env callee scheme s


recordSubst :: Env -> String -> R.TType -> R.Subst -> M ()
recordSubst env callee scheme s =
  mapM_ one [ (v, t) | (v, R.KAny) <- R.tvars scheme, Just t <- [Map.lookup v s] ]
  where
    one (v, t) =
      do  mapM_ (\d -> fact (EqCheck.Reach (_encl env) callee v d)) (eqTypeIn env t)
          mapM_ (flowFrom v) [ n | (n, R.KAny) <- R.tvars t ]
    flowFrom v n
      | Just a <- Map.lookup n (_topVars env) = fact (EqCheck.Flow (_encl env) (_encl env) a callee v)
      | Just lid <- Map.lookup n (_letVars env) = fact (EqCheck.Flow (_encl env) lid n callee v)
      | otherwise = return ()


data EqF
  = Structural            -- ^ Elm's `==` gives C's answer
  | EqFn Can.Expr         -- ^ this function (of two arguments) does
  | Cannot String         -- ^ neither (why)


-- | the first type with its own `eq` that a value of the type `t` can hold (through the constructors of custom types)
eqTypeIn :: Env -> R.TType -> Maybe String
eqTypeIn env =
  go Set.empty
  where
    go seen t =
      case R.strip t of
        t'@(R.TCon h n args)
          | hasMember env h n "eq" -> Just (typeText t')
          | otherwise ->
              let
                tid = Members.typeId h n
                fields =
                  case Map.lookup tid (_unions env) of
                    Just (vars, ctors) | Set.notMember tid seen ->
                      let s = Map.fromList (zip vars args) in
                      [ substT s (R.canToTType ct) | ct <- concat ctors ]
                    _ -> []
              in
              firstJust (map (go seen) args ++ map (go (Set.insert tid seen)) fields)
        R.TPair a b -> firstJust [go seen a, go seen b]
        R.TTriple a b c -> firstJust [go seen a, go seen b, go seen c]
        R.TRecord fs e -> firstJust (map (go seen) (Map.elems fs ++ Maybe.maybeToList e))
        _ -> Nothing
    firstJust = Maybe.listToMaybe . Maybe.catMaybes
