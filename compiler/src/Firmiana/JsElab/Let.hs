{-# OPTIONS_GHC -Wall #-}
{-# LANGUAGE PatternGuards #-}
module Firmiana.JsElab.Let
  ( bindDef
  , letInstance
  , usesOf
  , groupBySubst
  , renameDef
  , renameUses
  )
  where


-- Firmiana.JsElab: let definitions: instances, uses and renaming.


import qualified Data.Map as Map
import qualified Data.Set as Set
import qualified AST.Canonical as Can
import qualified AST.Prim.Name as N
import qualified Reporting.Annotation as A
import qualified Type.Readout as R
import qualified Type.Recorder as Recorder

import Firmiana.JsElab.Base (Env(..))
import Firmiana.JsElab.Types (children, letId, defNameOf, nodeType, substT, superBindings, hasSuper, superOk)



-- a let definition: its recorded scheme (the type of the definition, with the variables it is generalized over)
bindDef :: Env -> Can.Def -> Env
bindDef env def =
  let
    A.At region name =
      case def of
        Can.Def n _ _ -> n
        Can.TypedDef n _ _ _ _ -> n
    scheme = fmap (substT (_subst env)) (Map.lookup (Recorder.defKey region name) (R._defs (_typed env)))
    lid = letId env region name
    generalized = maybe [] (\sc -> [ n | (n, R.KAny) <- R.tvars sc, Map.notMember n (_topVars env) ]) scheme
  in
  env { _locals = Map.insert name scheme (_locals env)
      , _letIds = Map.insert name lid (_letIds env)
      , _letVars = foldr (\n -> Map.insert n lid) (_letVars env) generalized
      , _allLocals = Map.insert name scheme (_allLocals env)
      , _allLetVars = foldr (\n -> Map.insert n lid) (_allLetVars env) generalized
      , _generalizedBy = foldr (\n -> Map.insertWith Set.union n (Set.singleton name)) (_generalizedBy env) generalized
      }


-- | (risk 2) a let definition generalized over a restricted variable (`number`, `comparable`, `appendable`) that a use
-- gives a type Elm's kernels do not handle (`let lt = (<=) in lt (Money 4) (Money 5)`): when every use gives it the same
-- instance, its body is elaborated at that instance and the name is monomorphic in the rest; otherwise Nothing (the uses
-- stay unresolved, refused)
letInstance :: Env -> Can.Def -> Can.Expr -> Maybe R.Subst
letInstance env def rest =
  do  let A.At region name = defNameOf def
      scheme <- fmap (substT (_subst env)) (Map.lookup (Recorder.defKey region name) (R._defs (_typed env)))
      if not (hasSuper scheme) then Nothing else Just ()
      insts <- mapM (nodeType env) (usesOf name rest)
      substs <- either (const Nothing) Just (mapM (R.matchT scheme) insts)
      let fine s = all (uncurry superOk) (superBindings scheme s)
      case substs of
        s : others
          | not (all fine substs)
          , all (sameOn scheme s) others ->
              Just (Map.filterWithKey (\v _ -> v `elem` map fst (R.tvars scheme)) s)
        _ -> Nothing
  where
    sameOn scheme a b =
      all (\(v, _) -> case (Map.lookup v a, Map.lookup v b) of { (Just x, Just y) -> R.eqT x y; (Nothing, Nothing) -> True; _ -> False }) (R.tvars scheme)


-- the uses of a local name (Elm has no shadowing, so every `VarLocal name` is this definition)
usesOf :: N.Name -> Can.Expr -> [Can.Expr]
usesOf name located@(A.At _ expr) =
  case expr of
    Can.VarLocal n | n == name -> [located]
    _ -> concatMap (usesOf name) (children expr)


-- the uses grouped by their instance (equal on the variables of the scheme), in the order of their first use
groupBySubst :: [String] -> [(A.Region, R.Subst)] -> [(R.Subst, [A.Region])]
groupBySubst vars =
  foldl add []
  where
    add groups (r, s) =
      case break (same s . fst) groups of
        (before, (s', rs) : after) -> before ++ (s', rs ++ [r]) : after
        _ -> groups ++ [(s, [r])]
    same a b =
      all (\v -> case (Map.lookup v a, Map.lookup v b) of { (Just x, Just y) -> R.eqT x y; (Nothing, Nothing) -> True; _ -> False }) vars


renameDef :: N.Name -> Can.Def -> Can.Def
renameDef new def =
  case def of
    Can.Def (A.At r _) args b -> Can.Def (A.At r new) args b
    Can.TypedDef (A.At r _) free args b t -> Can.TypedDef (A.At r new) free args b t


-- the uses of `name` at the regions of the map, renamed (Elm has no shadowing)
renameUses :: N.Name -> Map.Map A.Region N.Name -> Can.Expr -> Can.Expr
renameUses name renames =
  go
  where
    go (A.At r expr) =
      A.At r $
        case expr of
          Can.VarLocal n | n == name, Just new <- Map.lookup r renames -> Can.VarLocal new
          Can.List es -> Can.List (map go es)
          Can.Negate e -> Can.Negate (go e)
          Can.Binop a b c d l x -> Can.Binop a b c d (go l) (go x)
          Can.Lambda ps e -> Can.Lambda ps (go e)
          Can.Call f as -> Can.Call (go f) (map go as)
          Can.If bs e -> Can.If (map (\(c, x) -> (go c, go x)) bs) (go e)
          Can.Let d e -> Can.Let (goDef d) (go e)
          Can.LetRec ds e -> Can.LetRec (map goDef ds) (go e)
          Can.LetDestruct p x e -> Can.LetDestruct p (go x) (go e)
          Can.Case e bs -> Can.Case (go e) [ Can.CaseBranch p (go b) | Can.CaseBranch p b <- bs ]
          Can.Access e f -> Can.Access (go e) f
          Can.Update n e fs -> Can.Update n (go e) (fmap (\(Can.FieldUpdate fr x) -> Can.FieldUpdate fr (go x)) fs)
          Can.Record fs -> Can.Record (fmap go fs)
          Can.Pair a b -> Can.Pair (go a) (go b)
          Can.Triple a b c -> Can.Triple (go a) (go b) (go c)
          _ -> expr
    goDef def =
      case def of
        Can.Def n args b -> Can.Def n args (go b)
        Can.TypedDef n free args b t -> Can.TypedDef n free args (go b) t
