{-# OPTIONS_GHC -Wall #-}
{-# LANGUAGE PatternGuards #-}
module Firmiana.JsElab.Facts
  ( fact
  , softTrouble
  , recordGlobal
  , recordUse
  , recordSubst
  , EqF(..)
  , eqTypeIn
  )
  where


-- Firmiana.JsElab: the facts for the whole program check of Firmiana.JsEqCheck.


import Control.Monad (foldM)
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
import qualified Firmiana.JsEqCheck as EqCheck
import qualified Type.Readout as R

import Firmiana.JsElab.Base (Env(..), St(..), M)
import qualified Firmiana.JsElab.Needs as Needs
import Firmiana.JsElab.Types (hasMember, typeText, substT)



-- EQUALITY (JS-d3, scope 5)


-- | a fact of the `eq` check (Firmiana.JsEqCheck)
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


-- | the first type with its own `eq` that a value of the type `t` can hold (through the constructors of custom types).  The
-- constructors of a custom type are searched once in all, not once per path to it: a second search could only find what the
-- first one found (its arguments are searched each time, before its constructors)
eqTypeIn :: Env -> R.TType -> Maybe String
eqTypeIn env t0 =
  either Just (const Nothing) (go Set.empty t0)
  where
    go :: Set.Set String -> R.TType -> Either String (Set.Set String)
    go seen t =
      case R.strip t of
        t'@(R.TCon h n args)
          | hasMember env h n "eq" -> Left (typeText t')
          | otherwise ->
              do  seen1 <- foldM go seen args
                  let tid = Members.typeId h n
                  case Map.lookup tid (_unions env) of
                    Just (vars, ctors) | Set.notMember tid seen1 ->
                      let s = Map.fromList (zip vars args) in
                      foldM go (Set.insert tid seen1) [ substT s (R.canToTType ct) | ct <- concat ctors ]
                    _ -> Right seen1
        R.TPair a b -> foldM go seen [a, b]
        R.TTriple a b c -> foldM go seen [a, b, c]
        R.TRecord fs e -> foldM go seen (Map.elems fs ++ Maybe.maybeToList e)
        _ -> Right seen
