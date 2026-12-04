{-# OPTIONS_GHC -Wall #-}
{-# LANGUAGE PatternGuards #-}
module Ficus.Mono.WrapperMain
  ( Plan
  , unfold
  , finish
  )
  where


-- Ficus COMPAT-a (item A): a program that reaches its worker call (`Platform.worker`, or the overlay's browser programs) through
-- functions of its own or of a package (`gameApp Tick r`, `appWithTick`, spa's `Api.application`).
--
-- Elm decides the kind of the program by the value `main` evaluates to. The C generator needs the worker call in `main`'s body, with
-- `update`, `subscriptions` and the view as clones that capture nothing. Ficus.Mono.CliProgram and BrowserProgram do that for one
-- level (the overlay's own functions). Here the calls are followed from `main` to the worker call: calls of named functions,
-- `let` bindings, and patterns that cannot fail. Every parameter and `let` value on the way becomes a top level value of its own (a
-- record: one per field; a name, literal or constant: itself), and the locals in the clones lifted out of those functions (the
-- lambdas of `init`, `update`, `view`, local functions) are replaced by those values, so nothing is captured. Each value is
-- evaluated once, before `init`, as in Elm. A program whose choice of worker depends on an `if` or a `case` is not followed
-- (BrowserProgram.wrapperErrors reports it).
--
-- `unfold` runs after the specializer has drained the program and before the worker phase (it puts the worker call into `main`);
-- `finish` runs after the worker phase, which makes more clones lifted out of the same functions.


import qualified Data.Map.Strict as Map
import qualified Data.Set as Set

import Ficus.Mono.Class (Class(..), Key(..))
import Ficus.Mono.CliProgram (mapChildren, substLocals)
import Ficus.Mono.Free (patBinders)
import Ficus.Mono.Ir


-- | the locals of each function on the way, as the values that replace them
data Plan = Plan CloneId (Map.Map CloneId (Map.Map String MExpr))


data St =
  St
    { stNext :: Int
    , stDone :: Map.Map CloneId MDef
    , stEnvs :: Map.Map CloneId (Map.Map String MExpr)
    }


-- | `main`'s clone, the next free clone id, the clones; Nothing: nothing to do (main has its worker call, or applies a function
-- whose body is one: CliProgram.unfoldMain) or the way cannot be followed
unfold :: CloneId -> Int -> Map.Map CloneId MDef -> Maybe (Plan, Int, Map.Map CloneId MDef)
unfold root next done =
  case Map.lookup root done >>= \rd -> fmap ((,) rd) (mdBody rd) of
    Just (rootDef, body)
      | not (isWorker body), not (oneLevel body) ->
          do  (Found cls wk i, st) <- follow done (Set.singleton root) root Map.empty body [] (St next done (Map.singleton root Map.empty))
              let rootDef' = rootDef { mdBody = Just (MExpr cls (MCall wk [MExpr CRef (MGlobal i)])) }
              return (Plan root (stEnvs st), stNext st, Map.insert root rootDef' (stDone st))
    _ -> Nothing
  where
    oneLevel e =
      case mNode e of
        MCall (MExpr _ (MGlobal p)) _ | Just b <- Map.lookup p done >>= mdBody -> isWorker b
        _ -> False


isWorker :: MExpr -> Bool
isWorker e =
  case mNode e of
    MCall (MExpr _ (MKernel "elm/core:Platform.worker" _)) _ -> True
    _ -> False


-- | the worker call found: its class, its kernel, the clone of `init`
data Found = Found Class MExpr CloneId


-- | `follow clones seen owner env e args`: `e`, an expression of the function `owner` whose locals so far are `env`, applied to
-- `args` (already in terms of values), down to the worker call
follow :: Map.Map CloneId MDef -> Set.Set CloneId -> CloneId -> Map.Map String MExpr -> MExpr -> [MExpr] -> St -> Maybe (Found, St)
follow done seen owner env e args st =
  case mNode e of
    MCall wk@(MExpr _ (MKernel "elm/core:Platform.worker" _)) (MExpr _ (MGlobal i) : _)
      | null args -> Just (Found (mRep e) wk i, st)
    MCall f as -> follow done seen owner env f (map (inEnv env) as ++ args) st
    MLetVal x v b ->
      let (v', st') = bind owner x (inEnv env v) st
      in continue (Map.insert x v' env) b st'
    MCase s [(p, b)]
      | irrefutable p ->
          let (s', st1) = bind owner "case" (inEnv env s) st
              one (env1, st0) (n, c) =
                let (x, st2) = bind owner n (MExpr c (MCase s' [(p, MExpr c (MLocal n))])) st0
                in (Map.insert n x env1, st2)
              (env', st3) = foldl one (env, st1) (patBinders p)
          in continue env' b st3
    MLocal x | Just v <- Map.lookup x env -> follow done seen owner Map.empty v args st
    MAccess _ _ _ | e' <- inEnv env e, MGlobal _ <- mNode e' -> follow done seen owner Map.empty e' args st
    MGlobal c
      | Just d <- Map.lookup c done, Just body <- mdBody d, not (Set.member c seen) ->
          let inherited = Map.withoutKeys (inheritedEnv (stDone st) (stEnvs st) d) (paramNames d)
              n = length (mdParams d)
              (mine, rest) = splitAt n args
              param (env1, st0) ((name, _), a) = let (x, st1) = bind c name a st0 in (Map.insert name x env1, st1)
              (env', st') = foldl param (inherited, st) (zip (mdParams d) mine)
          in if length mine < n
               then Nothing
               else follow done (Set.insert c seen) c env' body rest (st' { stEnvs = Map.insert c env' (stEnvs st') })
    _ -> Nothing
  where
    continue env' b st' =
      follow done seen owner env' b args (st' { stEnvs = Map.insert owner env' (stEnvs st') })


irrefutable :: MPat -> Bool
irrefutable (MPat _ n) =
  case n of
    PWild -> True
    PVar _ -> True
    PRecord _ -> True
    PTuple ps -> all irrefutable ps
    PAlias p _ -> irrefutable p
    _ -> False


-- | the value that stands for a local: a name or literal itself, a record with each field bound, else a new top level value
bind :: CloneId -> String -> MExpr -> St -> (MExpr, St)
bind owner name v st =
  case mNode v of
    MGlobal _ -> (v, st)
    MLit _ -> (v, st)
    MKernel _ _ -> (v, st)
    MCtor _ _ _ -> (v, st)
    MRecord fs ->
      let one (acc, st0) (f, x) = let (x', st1) = bind owner (name ++ "." ++ f) x st0 in (acc ++ [(f, x')], st1)
          (fs', st') = foldl one ([], st) fs
      in (MExpr (mRep v) (MRecord fs'), st')
    _ ->
      let c = CloneId (stNext st)
          base = maybe "main" mdName (Map.lookup owner (stDone st))
          d = MDef c (base ++ "$" ++ name) (Key []) Value [] (mRep v) (Just v) Nothing [] Nothing [] [] Nothing False
      in (MExpr (mRep v) (MGlobal c), st { stNext = stNext st + 1, stDone = Map.insert c d (stDone st) })


paramNames :: MDef -> Set.Set String
paramNames = Set.fromList . map fst . mdParams


-- | the locals of the functions that `d` was lifted out of, as far as `d` can see them (a parameter in between hides one)
inheritedEnv :: Map.Map CloneId MDef -> Map.Map CloneId (Map.Map String MExpr) -> MDef -> Map.Map String MExpr
inheritedEnv done envs d =
  case mdLifted d of
    Nothing -> Map.empty
    Just a ->
      case (Map.lookup a envs, Map.lookup a done) of
        (Just env, _) -> env
        (Nothing, Just ad) -> Map.withoutKeys (inheritedEnv done envs ad) (paramNames ad)
        _ -> Map.empty


-- `e` with the locals of `env` replaced, and the field accesses of record values taken
inEnv :: Map.Map String MExpr -> MExpr -> MExpr
inEnv env = simplify . substLocals env


simplify :: MExpr -> MExpr
simplify e =
  case mNode e of
    MAccess r n _ | MRecord fs <- mNode (simplify r), Just v <- lookup n fs -> v
    _ -> mapChildren simplify e


-- | after the worker phase: the clones lifted out of the functions on the way (and the new values) get the values for their
-- locals; they now belong to `main`
finish :: Maybe Plan -> Map.Map CloneId MDef -> Map.Map CloneId MDef
finish Nothing done = done
finish (Just (Plan root envs)) done = Map.map fix done
  where
    fix d
      | mdClone d == root || Map.member (mdClone d) envs = d
      | not (underWay d) = d
      | otherwise =
          let env = Map.withoutKeys (inheritedEnv done envs d) (paramNames d)
          in d { mdBody = fmap (inEnv env) (mdBody d)
               , mdLifted = if maybe False (`Map.member` envs) (mdLifted d) then Just root else mdLifted d }
    underWay d =
      case mdLifted d of
        Nothing -> False
        Just a -> Map.member a envs || maybe False underWay (Map.lookup a done)
