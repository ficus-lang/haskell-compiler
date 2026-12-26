{-# OPTIONS_GHC -Wall #-}
{-# LANGUAGE PatternGuards #-}
module Firmiana.Mono.Spec.Inference
  ( deadByMembers
  , determinedByMembers
  )
  where


-- Firmiana.Mono.Spec: requirements decided by selectors and members.


import Control.Monad (foldM)
import Control.Monad.State.Strict (gets)
import qualified Data.List as List
import qualified Data.Map.Strict as Map
import qualified AST.IterMembers as IterMembers
import qualified AST.Canonical as Can
import qualified AST.Constraints as Constraints
import qualified AST.Prim.Name as N
import qualified AST.Selectors as Selectors
import Firmiana.Mono.Class
import qualified Firmiana.Mono.Members as Members
import qualified Firmiana.Mono.Determined as Determined
import qualified Reporting.Annotation as A
import Type.Dump (Ctx(..), calleeId, defKeyOf, schemeOf)
import Type.Readout
import qualified Type.Recorder as Recorder

import Firmiana.Mono.Spec.Base (Env, Src(..), S(..), SM, SEnv(..), report)
import Firmiana.Mono.Spec.Types (mtypeOf)



-- | (A5a, D2) a variable of a clone's body that is not in its key (dead: Elm would default it) but is the type a member
-- decides at one of the body's constrained calls: `b` in the inferred `get2 w = get (get w)`, where the inner call's
-- member `W.f : W -> T` says `b := T`, which the outer call needs for its subject.  To a fixpoint over the body.
deadByMembers :: SEnv -> Can.Expr -> SM Env
deadByMembers se0 body =
  loop (0 :: Int) se0 Map.empty
  where
    nodes = Determined.subExprs body

    -- (A5f, review B2) to a fixpoint: each round binds at least one more variable, so the variables of the body bound it; the
    -- cap is a guard against a bug, and says so
    loop :: Int -> SEnv -> Env -> SM Env
    loop rounds se acc =
      do  found <- foldM (collect se) Map.empty nodes
          let new = Map.difference found acc
          if Map.null new
            then return acc
            else if rounds >= specFixpointCap
              then report ("the types decided by attached functions in " ++ seDid se0 ++ " did not settle after "
                           ++ show specFixpointCap ++ " rounds") >> return (Map.union acc new)
              else loop (rounds + 1) (se { seEnv = Map.union new (seEnv se) }) (Map.union acc new)

    collect :: SEnv -> Env -> Can.Expr -> SM Env
    collect se acc (A.At region e) =
      do  tops <- gets sTops
          let ctx = seCtx se
          let raw = Map.lookup (Recorder.exprKey region e) (_nodes (_typed ctx))
          -- (ITER-d) only a variable of the node's own type can be a variable of this body: one that only the `where` lines
          -- of the callee have keeps the callee's name at every use (`schemeOf`), and each use decides it for itself
          let here = maybe [] Determined.typeVarNames raw
          let instance_ = raw >>= schemeOf ctx e >>= \(scheme, inst) -> either (const Nothing) (\s0 -> Just (scheme, s0)) (matchT scheme inst)
          case (calleeId ctx e >>= \cid -> Map.lookup cid tops, e) of
            (Just src, _) | Constraints.hiddenCount (srcDef src) > 0, Just (scheme, s0) <- instance_ ->
              do  s <- determinedByMembers se (srcDef src) scheme s0
                  return (bindDead here se acc s0 s)
            -- (A5b) a selector: its member type is decided by the member of its subject's exact type
            (_, Can.VarForeign h _ ann) | Selectors.isAttachedHome h, Just p <- Selectors.parts ann, Just (scheme, s0) <- instance_ ->
              do  s <- selectorDetermined se p scheme s0
                  return (bindDead here se acc s0 s)
            _ -> return acc

    bindDead here se acc s0 s =
      let dead n = not (Map.member n (seEnv se)) && not (Map.member n acc) in
      Map.union acc $ Map.fromList
        [ (n, ByType m)
        | (v, TVar n _ _) <- Map.toList s0
        , dead n
        , n `elem` here
        , Just t <- [Map.lookup v s]
        , not (isVar t)
        , Right m <- [mtypeOf (seEnv se) t]
        , m /= TyCon "ref" []
        ]

    isVar t = case t of { TVar {} -> True; _ -> False }


-- | (A5f) the guard of the fixpoints of deadByMembers and determinedByMembers (they end long before: one round per nesting level)
specFixpointCap :: Int
specFixpointCap =
  10000


-- | (A5b) the variables of a selector's type that the member of its subject's exact type decides (`b` in `f : a -> b` at
-- `a := W`, with `W.f : W -> T`): Firmiana.Mono.Determined, as for one constraint of a constrained definition
selectorDetermined :: SEnv -> Selectors.Parts -> TType -> Subst -> SM Subst
selectorDetermined se p scheme s =
  case Map.lookup (Selectors._subject p) s of
    Just subjectType | not (isHole (Selectors._subject p)), Right (TyCon tid _) <- mtypeOf (seEnv se) subjectType ->
      do  tops <- gets sTops
          case Map.lookup (tid ++ "$$" ++ N.toChars (Selectors._member p)) tops of
            Just msrc | Just mscheme <- Map.lookup (defKeyOf (srcDef msrc)) (_defs (_typed (srcCtx msrc))) ->
              let
                known = Map.filterWithKey (\n _ -> not (isHole n)) s
                memberType = snd (Members.peel (Constraints.hiddenCount (srcDef msrc)) mscheme)
              in
              return (Map.union (Determined.fill isHole (Determined.substitute known scheme) memberType) s)
            _ | any isHole (Determined.typeVarNames scheme) ->
                  -- (A5f, review M1) never left at `ref`: see determinedByMembers
                  do  report ("cannot decide the type of the attached function `" ++ N.toChars (Selectors._member p) ++ "` at the type "
                              ++ mtypeText (TyCon tid []) ++ " in " ++ seDid se)
                      return s
            _ -> return s
    _ -> return s
  where
    isHole n =
      case Map.lookup n s of
        Nothing -> True
        Just (TVar m _ _) -> not (Map.member m (seEnv se))
        Just _ -> False


-- | (A5a, D2) the instance of a constrained definition at a use gives the types of the variables of its type; a variable
-- that only occurs in the member type of a constraint (`a has f : a -> z`) is decided by the member of the subject's
-- exact type (Firmiana.Mono.Determined).  To a fixpoint, so that a member type decides the subject of the next constraint.
determinedByMembers :: SEnv -> Can.Def -> TType -> Subst -> SM Subst
determinedByMembers se def scheme s0 =
  loop (0 :: Int) s0
  where
    hidden = Constraints.hiddenOfDef def
    (types, _) = Members.peel (length hidden) scheme
    subjects = Members.subjectNames def scheme

    isHole s n =
      case Map.lookup n s of
        Nothing -> True
        Just (TVar m _ _) -> not (Map.member m (seEnv se))
        Just _ -> False

    -- (A5f, review B2) to a fixpoint (each round decides at least one more variable), with a guard
    loop :: Int -> Subst -> SM Subst
    loop rounds s =
      do  s' <- foldM step s (zip3 hidden subjects types)
          if Map.keys (Map.filterWithKey (\n _ -> not (isHole s' n)) s') == Map.keys (Map.filterWithKey (\n _ -> not (isHole s n)) s)
            then return s'
            else if rounds >= specFixpointCap
              then report ("the types decided by attached functions at a call in " ++ seDid se ++ " did not settle after "
                           ++ show specFixpointCap ++ " rounds") >> return s'
              else loop (rounds + 1) s'

    step :: Subst -> (Constraints.Hidden, Maybe String, TType) -> SM Subst
    step s (Constraints.Hidden _ member _, Just subject, tipe)
      | not (isHole s subject)
      , any (isHole s . fst) (tvarsOf tipe)
      , Just subjectType <- Map.lookup subject s
      , Right (TyCon tid _) <- mtypeOf (seEnv se) subjectType =
          do  tops <- gets sTops
              -- (ITER-d) `toIter`/`fromIter` of a built-in container: the scheme of the conversion of `Iter`
              case Map.lookup (maybe (tid ++ "$$" ++ N.toChars member) ("author/project:Iter." ++) (IterMembers.conversion tid (N.toChars member))) tops of
                Just msrc | Just mscheme <- Map.lookup (defKeyOf (srcDef msrc)) (_defs (_typed (srcCtx msrc))) ->
                  let
                    known = Map.filterWithKey (\n _ -> not (isHole s n)) s
                    constraint = substKnown known tipe
                    memberType = snd (Members.peel (Constraints.hiddenCount (srcDef msrc)) mscheme)
                  in
                  return (Map.union (Determined.fill (isHole s) constraint memberType) s)
                _ -> undecided s member subjectType tipe
    step s (Constraints.Hidden _ member _, Just subject, tipe)
      | not (isHole s subject)
      , any (isHole s . fst) (tvarsOf tipe)
      , Just subjectType <- Map.lookup subject s =
          undecided s member subjectType tipe
    step s _ = return s

    -- (A5f, review M1) a variable of the constraint that only the member of the subject could decide, but the subject has no
    -- definition of the member to decide it from (a built-in type): never left at `ref` (a wrong program), an error.  Signature
    -- `where` lines with a well known name have its shape (Canonicalize.Constraints), so this is a guard.
    undecided s member subjectType tipe =
      do  report ("cannot decide the type variables " ++ List.intercalate ", " [ "`" ++ n ++ "`" | (n, _) <- tvarsOf tipe, isHole s n ]
                  ++ " of the constraint `has " ++ N.toChars member ++ "` of " ++ seDid se ++ ": the type "
                  ++ either (const "?") mtypeText (mtypeOf (seEnv se) subjectType) ++ " has no definition of `" ++ N.toChars member ++ "`")
          return s

    tvarsOf t =
      case t of
        TCon _ _ args -> concatMap tvarsOf args
        TFun a b -> tvarsOf a ++ tvarsOf b
        TRecord fields ext -> concatMap tvarsOf (Map.elems fields) ++ maybe [] tvarsOf ext
        TPair a b -> tvarsOf a ++ tvarsOf b
        TTriple a b c -> tvarsOf a ++ tvarsOf b ++ tvarsOf c
        TVar n k _ -> [(n, k)]
        TAlias _ _ args real -> concatMap (tvarsOf . snd) args ++ tvarsOf real
        _ -> []

    substKnown known t =
      case t of
        TCon h n args -> TCon h n (map (substKnown known) args)
        TFun a b -> TFun (substKnown known a) (substKnown known b)
        TRecord fields ext -> TRecord (Map.map (substKnown known) fields) (fmap (substKnown known) ext)
        TPair a b -> TPair (substKnown known a) (substKnown known b)
        TTriple a b c -> TTriple (substKnown known a) (substKnown known b) (substKnown known c)
        TVar n _ _ -> Map.findWithDefault t n known
        TAlias h n args real -> TAlias h n [ (v, substKnown known x) | (v, x) <- args ] (substKnown known real)
        _ -> t
