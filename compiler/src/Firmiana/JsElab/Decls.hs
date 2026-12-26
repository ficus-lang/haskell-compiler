{-# OPTIONS_GHC -Wall #-}
{-# LANGUAGE PatternGuards #-}
module Firmiana.JsElab.Decls
  ( elaborate
  )
  where


-- Firmiana.JsElab: the declarations of a module.


import Control.Monad.State.Strict (runState, get, gets, put, modify')
import qualified Data.List as List
import qualified Data.Map as Map
import qualified Data.Maybe as Maybe
import qualified Data.Set as Set
import qualified AST.Canonical as Can
import qualified AST.Constraints as Constraints
import qualified AST.Members as Members
import qualified AST.Prim.Name as N
import qualified Elm.ModuleName as ModuleName
import qualified Firmiana.ResolveTrace as ResolveTrace
import qualified AST.Prim.Module as Module
import qualified AST.Prim.TypeVar as TV
import qualified Reporting.Annotation as A
import qualified Type.Readout as R
import qualified Type.Recorder as Recorder

import Firmiana.JsElab.Base (Result(..), Env(..), Unions, St(..), M, freshHidden)
import Firmiana.JsElab.Types (bindPatterns, defBody, defNameOf)
import Firmiana.JsElab.LetChoice (relevantVars)
import Firmiana.JsElab.Needs (Walk(..))
import qualified Firmiana.JsElab.Needs as Needs
import Firmiana.JsElab.Expr (elabDef, elabExpr)



-- | the member table of the module (Type.Members.toTable), the annotations of its top level definitions (constrained
-- ones as `$where` schemes), the recorded types
elaborate :: Map.Map String (Map.Map N.Name (Maybe Can.Annotation)) -> Unions -> Map.Map N.Name Can.Annotation -> R.Typed -> Can.Module -> Result
elaborate table unions annotations typed modul@(Can.Module home _ _ decls _ _ _ _) =
  let
    env = Env home table annotations typed Map.empty Map.empty Map.empty "" unions Map.empty Map.empty Map.empty "" Choose False Map.empty Map.empty Map.empty Map.empty
    (decls', st) = runState (elabDecls env decls) (St 0 0 False [] Map.empty [] 0 [] [] [] Needs.nothing Map.empty)
    -- (rule 3) the hoisted closures, as top level values in front of the definitions (the object graph orders them)
    hoisted = List.sortOn fst [ (n, e) | (n, e) <- Map.elems (_hoisted st) ]
    decls'' = foldr (\(n, e) rest -> Can.Declare (Can.Def (A.At A.zero n) [] e) rest) decls' hoisted
  in
  ResolveTrace.emit (reverse (_trace st)) $
  Result (modul { Can._decls = decls'' }) (_uses st) (_bad st) (List.nub (reverse (_refused st))) (_inferredDone st)
    (Set.toList (Set.fromList (_eqFacts st)))


elabDecls :: Env -> Can.Decls -> M Can.Decls
elabDecls env decls =
  case decls of
    Can.Declare d rest -> Can.Declare <$> elabTop env d <*> elabDecls env rest
    Can.DeclareRec d ds rest -> Can.DeclareRec <$> elabTop env d <*> mapM (elabTop env) ds <*> elabDecls env rest
    Can.SaveTheEnvironment -> return Can.SaveTheEnvironment


-- | (JS-d3, rule 5) a top level definition without a type annotation whose requirements the solver inferred (A5a; its
-- scheme is `$where real $inferred ($has$m a t) ..`) gets hidden parameters on JavaScript, in the order of its scheme, as a
-- written `where` has them (`total (a$has$add as jsd$h1) (a$has$zero as jsd$h2) xs`): every use passes them (rules 1 and
-- 2), and the uses in its body at its own variables (the recorded unique names) are the parameters (rule 2).  When a
-- requirement is not at a variable of the recorded type, the definition stays as it is and keeps its refusal marker.
elabTop :: Env -> Can.Def -> M Can.Def
elabTop env0 def =
  let
    A.At region name = defNameOf def
    -- the variables of its scheme by their unique names (the recorded type against the annotation)
    topVars =
      Maybe.fromMaybe Map.empty $
        do  Can.Forall _ t <- Map.lookup name (_annotations env0)
            recorded <- Map.lookup (Recorder.defKey region name) (R._defs (_typed env0))
            s <- either (const Nothing) Just (R.matchT (R.canToTType (maybe t fst (Constraints.unwrap t))) recorded)
            return (Map.fromList [ (n, v) | (v, x) <- Map.toList s, R.TVar n _ _ <- [R.strip x] ])
  in
  -- (LET-TIME) the choices of the let definitions are known only inside this definition
  modify' (\st -> st { _needs = Needs.nothing, _surveyed = Map.empty }) >>
  elabTop1 (env0 { _where = Module.toChars (ModuleName._module (_home env0)) ++ "." ++ Members.displayName name
                 , _encl = Members.homeChars (_home env0) ++ "." ++ N.toChars name
                 , _topVars = topVars
                 , _relevant = relevantVars (_typed env0) (defBody def) }) def


elabTop1 :: Env -> Can.Def -> M Can.Def
elabTop1 env def =
  case def of
    Can.Def (A.At region name) args body
      | Just (Can.Forall _ t) <- Map.lookup name (_annotations env)
      , Constraints.isInferred t
      , Just (real, required) <- Constraints.unwrap t
      , Just recorded <- Map.lookup (Recorder.defKey region name) (R._defs (_typed env))
      , Right s0 <- R.matchT (R.canToTType real) recorded ->
          do  -- a requirement at a variable that is not in the real type (`get2 w = get (get w)`: `c has f` for the
              -- result of the inner call): the members the body asks for at variables, followed from the known ones
              st0 <- get
              _ <- elabExpr (bindPatterns args env) body
              requests <- gets _requests
              put st0
              let s = follow requests required s0
              case mapM (uniqueOf s) required of
                Just keys -> withHidden keys
                Nothing -> elabDef env def
    _ ->
      elabDef env def
  where
    withHidden keys =
      case def of
        Can.Def located@(A.At _ name) args body ->
          do  locals <- mapM (const freshHidden) keys
              let hidden = [ A.At A.zero (Can.PAlias (A.At A.zero (Can.PVar (Constraints.marker v m))) l) | ((v, m, _), l) <- zip keys locals ]
                  dicts = Map.fromList [ ((n, N.toChars m), l) | ((_, m, n), l) <- zip keys locals ]
                  env' = env { _dicts = Map.union dicts (_dicts env) }
              modify' (\st -> st { _inferredDone = name : _inferredDone st })
              Can.Def located (hidden ++ args) <$> elabExpr (bindPatterns args env') body
        _ -> elabDef env def

    uniqueOf s (Constraints.Required m subject _) =
      case subject of
        Can.TVar v | Just (R.TVar n _ _) <- fmap R.strip (Map.lookup (TV.varToChars v) s) -> Just (TV.varToChars v, m, n)
        _ -> Nothing


-- | (JS-d3) the variables of requirements that the real type does not have: a requirement `v has m : t` whose `v` is known
-- (the unique variable `n`) and a request of the body for `m` at `n` with the member type `ti` give the variables of `t`
-- (matched against `ti`), until nothing changes
follow :: [(String, String, Maybe R.TType)] -> [Constraints.Required] -> R.Subst -> R.Subst
follow requests required =
  go (length required + 1)
  where
    go :: Int -> R.Subst -> R.Subst
    go fuel s =
      let s' = foldl step s required in
      if fuel <= 0 || Map.size s' == Map.size s then s' else go (fuel - 1) s'

    step s (Constraints.Required m subject t) =
      case subject of
        Can.TVar v | Just (R.TVar n _ _) <- fmap R.strip (Map.lookup (TV.varToChars v) s) ->
          case [ ti | (n', m', Just ti) <- requests, n' == n, m' == N.toChars m ] of
            ti : _ | Right s2 <- R.matchT (R.canToTType t) ti -> Map.union s s2
            _ -> s
        _ -> s
