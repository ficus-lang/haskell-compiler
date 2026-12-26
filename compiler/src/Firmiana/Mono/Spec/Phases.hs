{-# OPTIONS_GHC -Wall #-}
{-# LANGUAGE PatternGuards #-}
module Firmiana.Mono.Spec.Phases
  ( workerPhase
  , managerPhase
  )
  where


-- Firmiana.Mono.Spec: the worker and effect manager phases.


import Control.Monad (forM, when)
import Control.Monad.State.Strict (gets, modify')
import qualified Data.Map.Strict as Map
import qualified Data.Set as Set
import Firmiana.Mono.Class
import Firmiana.Mono.Ir
import Firmiana.Mono.Effects (Direction(..), Manager(..), managerKernelId)
import Type.Dump (Ctx(..), canonVars, defKeyOf, kindList)
import Type.Readout

import Firmiana.Mono.Spec.Base (CKey(..), Src(..), S(..), SM, report)
import Firmiana.Mono.Spec.Types (boxed)
import Firmiana.Mono.Spec.Keys (requestClone)
import Firmiana.Mono.Spec.Expr (drain, workerOps)
import Firmiana.Mono.Spec.WorkerWindow (workerArgs)



-- E1 STEP 3: THE PROGRAM'S UPDATE AND SUBSCRIPTIONS (docs/EFFECTS-DESIGN.md D-fx-3 amended)


-- | `update` and `subscriptions` of the worker become clones that the typed stepper of the C generator calls directly (the model as a
-- struct by value, never through a closure). They are appended to `main`'s worker call after `init`: `worker init update subscriptions`
-- (then the managers of step 2). Done after the first drain, so the clones of the rest of the program keep their ids (and names).
workerPhase :: CloneId -> SM ()
workerPhase root =
  do  made <- workerArgs workerOps
      case made of
        Nothing -> return ()
        Just args ->
          modify' (\st -> st { sDone = Map.adjust (appendWorkerArgs args) root (sDone st) })



-- E1 STEP 2: EFFECT MANAGERS (Firmiana.Mono.Effects)


-- | after the program is specialized: the managers whose leaves it uses are cloned (init, onEffects, onSelfMsg at the program's
-- `msg` class, cmdMap/subMap at every map pair), which can reach new leaves and map pairs, until nothing changes; then the table is
-- appended to the arguments of `main`'s worker call
managerPhase :: CloneId -> SM ()
managerPhase root =
  do  appMsg <- gets sAppMsg
      case appMsg of
        Nothing -> return ()
        Just msgC -> loop msgC Nothing
  where
    loop msgC seen =
      do  homes <- gets sLeafHomes
          pairs <- gets sMapPairs
          if seen == Just (homes, pairs)
            then
              do  entries <- mapM (requestManager msgC pairs) (Set.toList homes)
                  when (not (null entries)) $ modify' (\st -> st { sDone = Map.adjust (appendWorkerArgs entries) root (sDone st) })
            else
              do  mapM_ (requestManager msgC pairs) (Set.toList homes)
                  drain
                  loop msgC (Just (homes, pairs))


-- | the arguments added to `main`'s worker call (E1: managers in step 2, update and subscriptions in step 3)
appendWorkerArgs :: [MExpr] -> MDef -> MDef
appendWorkerArgs extra d =
  d { mdBody = fmap (\b -> case b of { MExpr c (MCall f args) -> MExpr c (MCall f (args ++ extra)); _ -> b }) (mdBody d) }


-- | the clones of one manager and its table entry `managerKernelId home (init, onEffects, onSelfMsg, cmdMaps.., subMaps..)`
requestManager :: Class -> Set.Set (Direction, Class, Class) -> String -> SM MExpr
requestManager msgC pairs home =
  do  mgrs <- gets sManagers
      let mg = Map.lookup home mgrs
      core <- mapM (\n -> managerClone (home ++ "." ++ n) (const (Just msgC))) ["init", "onEffects", "onSelfMsg"]
      cmdMaps <- if maybe True (\m -> mgCmd m == Nothing) mg then return [] else mapM (mapClone "cmdMap") [ (a, b) | (Cmd, a, b) <- Set.toList pairs ]
      subMaps <- if maybe True (\m -> mgSub m == Nothing) mg then return [] else mapM (mapClone "subMap") [ (a, b) | (Sub, a, b) <- Set.toList pairs ]
      -- E2: the entry starts with two flags, whether the manager has commands and subscriptions (the arity of its onEffects)
      let flag b = MExpr CI64 (MLit (LInt (if b then 1 else 0)))
      return (MExpr CRef (MCall (MExpr CRef (MKernel (managerKernelId home) (Key [])))
                (flag (maybe False (\m -> mgCmd m /= Nothing) mg) : flag (maybe False (\m -> mgSub m /= Nothing) mg)
                   : [ MExpr CRef (MGlobal c) | Just c <- core ++ cmdMaps ++ subMaps ])))
  where
    -- `cmdMap : (a -> b) -> MyCmd a -> MyCmd b`: the variables of the tagger's argument and result
    mapClone n (ca, cb) =
      managerCloneWith (home ++ "." ++ n) $ \scheme v ->
        case strip scheme of
          TFun f _ | TFun (TVar va _ _) (TVar vb _ _) <- strip f -> if v == va then Just ca else if v == vb then Just cb else Nothing
          _ -> Nothing
    managerClone did classOf = managerCloneWith did (\_ v -> classOf v)
    managerCloneWith did classOf =
      do  tops <- gets sTops
          case Map.lookup did tops of
            Nothing -> report ("the effect manager " ++ home ++ " has no `" ++ did ++ "`") >> return Nothing
            Just src ->
              case Map.lookup (defKeyOf (srcDef src)) (_defs (_typed (srcCtx src))) of
                Nothing -> report ("no scheme recorded for " ++ did) >> return Nothing
                Just scheme ->
                  do  let kinds = kindList scheme
                      parts <- forM (canonVars scheme) $ \(v, i) ->
                        case classOf scheme v of
                          Just c | (if i < length kinds then kinds !! i else "any") == "any" -> return (ByClass (boxed c))
                          _ -> report ("cannot key the variable " ++ v ++ " of the effect manager function " ++ did) >> return (ByClass CRef)
                      fmap Just (requestClone (CKey did Nothing (Key parts)) src)
