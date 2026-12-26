{-# OPTIONS_GHC -Wall #-}
module Firmiana.JsElab.LetChoice
  ( Walkers(..)
  , elabLet
  , atSite
  , relevantVars
  )
  where


-- Firmiana.JsElab: a let definition as it is, or as one copy per instance of its uses (JS-d3, scope 4; LET-TIME).
--
-- The definition is elaborated as it is when that gives no trouble, else as copies when those give none, else as it is (and
-- the program is refused).  The first walk elaborates everything as it is and notes for each let definition what both ways
-- need (Firmiana.JsElab.Needs); it elaborates a definition at the instances of its uses only where that can help.  Only when there was trouble a second walk follows, which knows every choice in advance: each
-- definition is elaborated once per copy that is in the result, not once per enclosing let.


import Control.Monad.State.Strict (get, gets, put, modify')
import qualified Data.Map as Map
import qualified Data.Maybe as Maybe
import qualified Data.Set as Set
import qualified AST.Canonical as Can
import qualified AST.Prim.Name as N
import qualified Reporting.Annotation as A
import qualified Type.Readout as R
import qualified Type.Recorder as Recorder
import qualified Type.Recorder.Key as Key

import Firmiana.JsElab.Base (Env(..), St(..), M, fromChars)
import Firmiana.JsElab.Let (bindDef, usesOf, groupBySubst, renameDef, renameUses)
import Firmiana.JsElab.Needs (Needs, Choice(..), Walk(..))
import qualified Firmiana.JsElab.Needs as Needs
import Firmiana.JsElab.Types (children, defNameOf, nodeType, substT)



-- | the walk over expressions and definitions (Firmiana.JsElab.Expr)
data Walkers =
  Walkers
    { _expr :: Env -> Can.Expr -> M Can.Expr
    , _def :: Env -> Can.Def -> M Can.Def
    }


elabLet :: Walkers -> Env -> A.Region -> Can.Def -> Can.Expr -> M Can.Expr
elabLet walkers env region def body =
  do  known <- gets (Needs.find key inst . _surveyed)
      case (_walk env, known) of
        (Choose, Just choice) ->
          choose choice

        (Choose, Nothing) ->
          do  st0 <- get
              (asItIs, choice) <- survey walkers (allGeneric env) key inst region def body
              st1 <- get
              if _troubles st1 == _troubles st0 && not (_inCopies env)
                then put st1 { _needs = _needs st0 } >> return asItIs
                else put st0 { _surveyed = _surveyed st1 } >> choose choice

        (Dry, Just choice) ->
          do  needing (Needs.whole choice)
              return (A.At region (Can.Let def body))

        _ ->
          do  before <- gets _needs
              (asItIs, choice) <- survey walkers env key inst region def body
              modify' (\st -> st { _needs = before })
              needing (Needs.whole choice)
              return asItIs
  where
    A.At nameRegion name = defNameOf def
    key = Recorder.defKey nameRegion name
    inst = instanceOf env key

    choose (Choice asItIs copied)
      | good asItIs || not (good copied) = generic
      | otherwise = letCopies walkers env region def body >>= maybe generic return

    good =
      Needs.satisfied (\n -> maybe False Maybe.isNothing (Map.lookup n (_locals env)))

    generic =
      do  def' <- _def walkers env def
          A.At region . Can.Let def' <$> _expr walkers (bindDef env def) body


-- | the definition as it is, and what both ways need.  `env` has no copied definitions; the needs so far are lost.
survey :: Walkers -> Env -> Key.DefKey -> Needs.Instance -> A.Region -> Can.Def -> Can.Expr -> M (Can.Expr, Choice)
survey walkers env key inst region def body =
  do  (def', defNeeds) <- withNeeds (_def walkers env def)
      (body', bodyNeeds) <- withNeeds (_expr walkers (bindDef env def) body)
      let here = Needs.both defNeeds bodyNeeds
          rest = Needs.given name bodyNeeds
      copied <-
        -- without trouble the copies are never asked for; with a trouble that no copy takes away they are useless
        if here == Needs.nothing || Needs.hopeless rest then return rest else
          case instances env def body of
            Nothing -> return Needs.never
            Just (_, groups) ->
              do  let left = foldr Needs.both rest [ Needs.untouched (changed s) defNeeds | (s, _, _) <- groups ]
                  if Needs.hopeless left then return left else
                    foldr Needs.both rest <$> mapM (\(s, _, uses) -> Needs.renamed (changed s) (siteVars env uses) <$> dry s) groups
      let choice = Choice (Needs.outside [name] here) copied
      modify' (\st -> st { _surveyed = Needs.insert key inst choice (_surveyed st) })
      return (A.At region (Can.Let def' body'), choice)
  where
    A.At _ name = defNameOf def

    changed s = Map.keysSet (Map.filterWithKey (\v t -> not (isItself v t)) s)

    dry s =
      do  st0 <- get
          (_, needs) <- withNeeds (_def walkers (copyEnv env s) { _walk = Dry } def)
          st1 <- get
          put st0 { _surveyed = _surveyed st1 }
          return needs


withNeeds :: M a -> M (a, Needs)
withNeeds walk =
  do  modify' (\st -> st { _needs = Needs.nothing })
      result <- walk
      needs <- gets _needs
      return (result, needs)


needing :: Needs -> M ()
needing needs =
  modify' (\st -> st { _needs = Needs.both (_needs st) needs })


-- every enclosing let definition as it is
allGeneric :: Env -> Env
allGeneric env =
  env { _walk = Survey, _locals = _allLocals env, _letVars = _allLetVars env, _inCopies = False }


copyEnv :: Env -> R.Subst -> Env
copyEnv env s =
  env { _subst = Map.union s (_subst env) }



-- COPIES


-- the instances of a let definition: the variables of its scheme, and its uses grouped by what they give them.  Nothing when a
-- use has no recorded type.
instances :: Env -> Can.Def -> Can.Expr -> Maybe ([String], [(R.Subst, [A.Region], [Can.Expr])])
instances env def body =
  do  let A.At region name = defNameOf def
      scheme <- substT (_subst env) <$> Map.lookup (Recorder.defKey region name) (R._defs (_typed env))
      let vars = map fst (R.tvars scheme)
          uses = usesOf name body
          instOf u = nodeType env u >>= \i -> either (const Nothing) Just (R.matchT scheme i)
      substs <- mapM instOf uses
      let groups = groupBySubst vars (zip [ r | A.At r _ <- uses ] (map (Map.filterWithKey (\v _ -> v `elem` vars)) substs))
          byRegion = Map.fromList [ (r, u) | u@(A.At r _) <- uses ]
      return (vars, [ (s, rs, Maybe.mapMaybe (`Map.lookup` byRegion) rs) | (s, rs) <- groups ])


-- | (JS-d3) a let definition elaborated once per instance of its uses: `let f = .. in .. f (Money 1) .. f (Vec 1 2)` is
-- `let f$jsd1 = ..(at Money).. in let f$jsd2 = ..(at Vec).. in .. f$jsd1 (Money 1) .. f$jsd2 (Vec 1 2)`.  Nothing when a
-- use has no recorded type.
letCopies :: Walkers -> Env -> A.Region -> Can.Def -> Can.Expr -> M (Maybe Can.Expr)
letCopies walkers env region def body =
  case instances env def body of
    Nothing -> return Nothing
    Just (_, groups) ->
      do  let A.At _ name = defNameOf def
              named = zip [ (1 :: Int) .. ] groups
              newName k = if length groups == 1 then name else fromChars (N.toChars name ++ "$jsd" ++ show k)
              renames = Map.fromList [ (r, newName k) | (k, (_, rs, _)) <- named, r <- rs ]
          copies <- mapM (\(k, (s, _, _)) -> _def walkers (copyEnv env s) (renameDef (newName k) def)) named
          let locals = foldr (\(k, _) -> Map.insert (newName k) Nothing) (Map.insert name Nothing (_locals env)) named
              generic = bindDef env def
          body' <- _expr walkers generic { _locals = locals, _letIds = _letIds env, _letVars = _letVars env, _inCopies = True } body
          let body'' = renameUses name renames body'
          return (Just (foldr (\d b -> A.At region (Can.Let d b)) body'' copies))



-- INSTANCES OF A PLACE


instanceOf :: Env -> Key.DefKey -> Needs.Instance
instanceOf env key =
  Needs.Instance types
    (Map.toList (Map.restrictKeys (_generalizedBy env) (Set.union relevant (Set.fromList (concatMap (map fst . R.tvars . snd) types)))))
  where
    relevant = Map.findWithDefault Set.empty key (_relevant env)
    types = [ (v, t) | (v, t) <- Map.toList (Map.restrictKeys (_subst env) relevant), not (isItself v t) ]


isItself :: String -> R.TType -> Bool
isItself v t =
  case R.strip t of
    R.TVar n _ _ -> n == v
    _ -> False


-- | the type variables in the recorded types of some expressions
siteVars :: Env -> [Can.Expr] -> Set.Set String
siteVars env exprs =
  Set.fromList (concatMap (concatMap (map fst . R.tvars) . recordedTypes (_typed env)) exprs)


recordedTypes :: R.Typed -> Can.Expr -> [R.TType]
recordedTypes typed (A.At region expr) =
  [ t | Just t <- [ Map.lookup (Recorder.exprKey region expr) (R._nodes typed), Map.lookup (Recorder.valueKey region expr) (R._nodes typed) ] ]


-- | the choice of the head of a use or of a literal: its troubles are those of this place (`exprs` have the types that decide,
-- `used` is the let definition that it names)
atSite :: Env -> [Can.Expr] -> [N.Name] -> M a -> M a
atSite env exprs used walk =
  do  before <- gets _needs
      (result, needs) <- withNeeds walk
      modify' (\st -> st { _needs = if needs == Needs.nothing then before else Needs.both before (Needs.atSite (siteVars env exprs) used needs) })
      return result


-- | for each let definition in an expression, the type variables that occur in the recorded types of the definition and of its
-- scope
relevantVars :: R.Typed -> Can.Expr -> Map.Map Key.DefKey (Set.Set String)
relevantVars typed =
  snd . go
  where
    go (A.At region expr) =
      let
        below = map go (children expr)
        own = recordedTypes typed (A.At region expr)
        defKeys =
          case expr of
            Can.Let d _ -> [keyOf d]
            Can.LetRec ds _ -> map keyOf ds
            _ -> []
        schemes = [ t | Just t <- map (\k -> Map.lookup k (R._defs typed)) defKeys ]
        vars = Set.unions (Set.fromList (concatMap (map fst . R.tvars) (own ++ schemes)) : map fst below)
        inside = Map.unions (map snd below)
      in
      (vars, foldr (\k -> Map.insert k vars) inside defKeys)

    keyOf d =
      let A.At region name = defNameOf d in Recorder.defKey region name
