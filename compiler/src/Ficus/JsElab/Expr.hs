{-# OPTIONS_GHC -Wall #-}
{-# LANGUAGE PatternGuards #-}
module Ficus.JsElab.Expr
  ( elabDef
  , elabExpr
  )
  where


-- Ficus.JsElab: the walk over expressions and definitions (one mutually recursive group).


import Control.Monad.State.Strict (gets, modify')
import qualified Data.Map as Map
import qualified Data.Set as Set
import qualified AST.Canonical as Can
import qualified AST.Constraints as Constraints
import qualified AST.Prim.Name as N
import qualified Elm.ModuleName as ModuleName
import qualified Reporting.Annotation as A
import qualified Type.Readout as R

import Ficus.JsElab.Base (Env(..), St(..), M, isVar)
import Ficus.JsElab.Types (bindPatterns, defNameOf, nodeType, valueType, sizedOf, validFor, isBasics)
import Ficus.JsElab.Facts (recordGlobal, recordUse)
import Ficus.JsElab.Let (bindDef, letInstance)
import Ficus.JsElab.LetChoice (Walkers(..), elabLet)
import qualified Ficus.JsElab.Needs as Needs
import Ficus.JsElab.Literals (intLiteral, floatLiteral)
import Ficus.JsElab.Operators (Head(..), applyHead, classify, opHead)



elabDef :: Env -> Can.Def -> M Can.Def
elabDef env0 def =
  let
    -- (rule 2) a constrained definition: its hidden parameters stand for the members at its own type variables
    env = env0 { _dicts = Map.union (Map.fromList [ ((v, N.toChars m), l) | Constraints.Hidden v m l <- Constraints.hiddenOfDef def ]) (_dicts env0) }
  in
  case def of
    Can.Def name args body ->
      Can.Def name args <$> elabExpr (bindPatterns args env) body
    Can.TypedDef name free args body tipe ->
      Can.TypedDef name free args <$> elabExpr (bindPatterns (map fst args) env) body <*> pure tipe


elabExpr :: Env -> Can.Expr -> M Can.Expr
elabExpr env located@(A.At region expr) =
  let at = A.At region in
  case expr of
    Can.Call func args ->
      do  args' <- mapM (elabExpr env) args
          (func', h) <- headOf env func
          applyHead region func' h args'

    Can.Binop op home name (Can.Forall fv scheme) l r ->
      do  l' <- elabExpr env l
          r' <- elabExpr env r
          let inst = R.TFun <$> valueType env l <*> (R.TFun <$> valueType env r <*> nodeType env located)
          recordGlobal env home name scheme inst
          h <- classify env region home name (R.canToTType scheme) Nothing inst
          case h of
            Keep -> return (at (Can.Binop op home name (Can.Forall fv scheme) l' r'))
            _ -> applyHead region (at (Can.VarForeign home name (Can.Forall fv scheme))) h [l', r']

    -- a literal at a sized type (`-128` at Int8): the value, as C makes it (`128` alone does not fit)
    Can.Negate (A.At _ (Can.Int n)) | Just t <- nodeType env located, Just _ <- sizedOf t ->
      intLiteral env region True n t located

    Can.Negate e ->
      do  e' <- elabExpr env e
          case nodeType env located of
            Just t | not (validFor "neg" t) ->
              do  h <- opHead env region (ModuleName.basics, N.negate) "neg" t
                  case h of
                    Keep -> return (at (Can.Negate e'))
                    _ -> applyHead region (at (Can.Negate e')) h [e']
            _ -> return (at (Can.Negate e'))

    Can.Int n ->
      case nodeType env located of
        Just t | not (validFor "add" t) -> intLiteral env region False n t located
        _ -> return located

    Can.Float _ ->
      case fmap R.strip (nodeType env located) of
        Just t | not (isBasics "Float" t) -> floatLiteral env region t located
        _ -> return located

    _ | isVar expr ->
      do  (func', h) <- headOf env located
          applyHead region func' h []

    Can.List es -> at . Can.List <$> mapM (elabExpr env) es
    Can.Lambda ps e -> at . Can.Lambda ps <$> elabExpr (bindPatterns ps env) e
    Can.If bs e -> at <$> (Can.If <$> mapM (\(c, x) -> (,) <$> elabExpr env c <*> elabExpr env x) bs <*> elabExpr env e)
    Can.Let d e ->
      case letInstance env d e of
        Just s ->
          do  let A.At _ name = defNameOf d
              d' <- elabLocalDef env { _subst = Map.union s (_subst env) } d
              at . Can.Let d' <$> elabExpr env { _locals = Map.insert name Nothing (_locals env), _allLocals = Map.insert name Nothing (_allLocals env) } e
        Nothing ->
          -- (JS-d3, scope 4) as it is, or, when it is polymorphic in a way JavaScript cannot dispatch, one copy per instance its
          -- uses give it (a use at a variable of the enclosing definition: that definition's parameter)
          elabLet (Walkers elabExpr elabLocalDef) env region d e
    Can.LetRec ds e ->
      do  let env' = foldl bindDef env ds
          ds' <- mapM (elabLocalDef env') ds
          e' <- elabExpr env' e
          -- (LET-TIME) the definitions of a group are never copied
          modify' (\st -> st { _needs = Needs.outside [ n | A.At _ n <- map defNameOf ds ] (_needs st) })
          return (at (Can.LetRec ds' e'))
    Can.LetDestruct p x e ->
      at <$> (Can.LetDestruct p <$> elabExpr env x <*> elabExpr (bindPatterns [p] env) e)
    Can.Case e bs ->
      at <$> (Can.Case <$> elabExpr env e <*> mapM (\(Can.CaseBranch p b) -> Can.CaseBranch p <$> elabExpr (bindPatterns [p] env) b) bs)
    Can.Access e f -> at . flip Can.Access f <$> elabExpr env e
    Can.Update n e fs ->
      at <$> (Can.Update n <$> elabExpr env e <*> traverse (\(Can.FieldUpdate r x) -> Can.FieldUpdate r <$> elabExpr env x) fs)
    Can.Record fs -> at . Can.Record <$> traverse (elabExpr env) fs
    Can.Pair a b -> at <$> (Can.Pair <$> elabExpr env a <*> elabExpr env b)
    Can.Triple a b c -> at <$> (Can.Triple <$> elabExpr env a <*> elabExpr env b <*> elabExpr env c)
    _ -> return located


-- the body of a let definition sees its own arguments as monomorphic names
elabLocalDef :: Env -> Can.Def -> M Can.Def
elabLocalDef env def =
  elabDef env def


headOf :: Env -> Can.Expr -> M (Can.Expr, Head)
headOf env located@(A.At region expr) =
  case expr of
    Can.VarLocal name ->
      case Map.lookup name (_locals env) of
        Just (Just scheme) ->
          do  mapM_ (\lid -> recordUse env lid scheme (nodeType env located)) (Map.lookup name (_letIds env))
              before <- gets _needs
              modify' (\st -> st { _needs = Needs.nothing })
              h <- classify env region (_home env) name scheme Nothing (nodeType env located)
              -- (LET-TIME) no trouble either when the definition is copied: the name is monomorphic then
              modify' (\st -> st { _needs = Needs.both before (Needs.orElse (_needs st) (Needs.names (Set.singleton name))) })
              return (located, h)
        _ -> return (located, Keep)

    Can.VarTopLevel home name ->
      case Map.lookup name (_annotations env) of
        Just (Can.Forall _ t) ->
          do  recordGlobal env home name t (nodeType env located)
              h <- classify env region home name (R.canToTType (Constraints.fullType t)) (Just t) (nodeType env located)
              return (located, h)
        Nothing -> return (located, Keep)

    Can.VarForeign home name (Can.Forall _ t) ->
      do  recordGlobal env home name t (nodeType env located)
          h <- classify env region home name (R.canToTType (Constraints.fullType t)) (Just t) (nodeType env located)
          return (located, h)

    Can.VarOperator _ home name (Can.Forall _ t) ->
      do  recordGlobal env home name t (nodeType env located)
          h <- classify env region home name (R.canToTType (Constraints.fullType t)) (Just t) (nodeType env located)
          return (located, h)

    _ ->
      do  e <- elabExpr env located
          return (e, Keep)
