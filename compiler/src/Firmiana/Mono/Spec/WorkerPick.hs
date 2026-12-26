{-# OPTIONS_GHC -Wall #-}
{-# LANGUAGE PatternGuards #-}
module Firmiana.Mono.Spec.WorkerPick
  ( beginWorker
  , endWorker
  , pickMain
  )
  where


-- Firmiana COMPAT-FIX1 (6): the worker call that `main` evaluates to.
--
-- `sWorkerFields` holds the `update`, `subscriptions` and view of one worker call, and `workerPhase` clones them for `main`. Every
-- worker call the specializer reaches sets it, and the queue decides the order: a Program value that is never `main`
-- (`let _ = studio Debug.toString "unused" in Browser.element {..}`, which Elm evaluates and drops) could be the last one, and then
-- `main`'s clones were made from its record, whose locals (`impl`) nothing binds. Each call is now noted by its `init` clone
-- (`beginWorker`, `endWorker`, with the clones that Spec.WorkerWindow already made for it), and `pickMain` makes `main`'s call the current one
-- before the worker phase. A program with one worker call does not change.


import Control.Monad.State.Strict (gets, modify')
import qualified Data.Map.Strict as Map
import qualified AST.Canonical as Can
import Firmiana.Mono.Ir
import Firmiana.Mono.Spec.Base (S(..), SM, SEnv(..))


-- | a worker call with a stepper, before its `init` is specialized (where `sWorkerFields` was always set): the current call, if
-- any, is kept with its clones
beginWorker :: (SEnv, Can.Expr, Can.Expr, [(String, Can.Expr)]) -> SM ()
beginWorker fields =
  do  st <- gets id
      let (saved, args) =
            case (sWorkerInit st, sWorkerFields st) of
              (Just i, Just f) -> (Map.insert i (f, sWorkerArgs st) (sWorkerSaved st), Nothing)
              _ -> (sWorkerSaved st, sWorkerArgs st)
      modify' (\s -> s { sWorkerFields = Just fields, sWorkerInit = Nothing, sWorkerArgs = args, sWorkerSaved = saved })


-- | its `init` clone, after that
endWorker :: CloneId -> SM ()
endWorker initId =
  modify' (\s -> s { sWorkerInit = Just initId })


-- | before the worker phase: the call whose `init` is in `main`'s worker call (in `main`, or in the function it applies) becomes current
pickMain :: CloneId -> SM ()
pickMain root =
  do  done <- gets sDone
      cur <- gets sWorkerInit
      saved <- gets sWorkerSaved
      case initOf done root of
        Just i | cur /= Just i, Just (f, args) <- Map.lookup i saved ->
          do  let saved' = Map.delete i saved
              st <- gets id
              let saved'' = case (cur, sWorkerFields st) of
                              (Just c, Just cf) -> Map.insert c (cf, sWorkerArgs st) saved'
                              _ -> saved'
              modify' (\s -> s { sWorkerFields = Just f, sWorkerInit = Just i, sWorkerArgs = args, sWorkerSaved = saved'' })
        _ -> return ()


-- the `init` clone of the worker call in the body of `main`, or of the function `main` applies
initOf :: Map.Map CloneId MDef -> CloneId -> Maybe CloneId
initOf done c =
  case Map.lookup c done >>= mdBody of
    Just (MExpr _ (MCall (MExpr _ (MKernel "elm/core:Platform.worker" _)) (MExpr _ (MGlobal i) : _))) -> Just i
    Just (MExpr _ (MCall (MExpr _ (MGlobal p)) _)) | p /= c ->
      case Map.lookup p done >>= mdBody of
        Just (MExpr _ (MCall (MExpr _ (MKernel "elm/core:Platform.worker" _)) (MExpr _ (MGlobal i) : _))) -> Just i
        _ -> Nothing
    _ -> Nothing
