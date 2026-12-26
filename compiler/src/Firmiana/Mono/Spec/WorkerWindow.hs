{-# OPTIONS_GHC -Wall #-}
module Firmiana.Mono.Spec.WorkerWindow
  ( Ops(..)
  , workerArgs
  , beforeClose
  )
  where


-- Firmiana ONCE-a (docs/notes/COMPAT-ONCE.md): the functions of the program's worker (`update`, `subscriptions`, a browser program's `view`
-- and URL functions) as clones.
--
-- They are cloned after the rest of the program (Spec.Phases workerPhase), so that its clones keep their numbers. But a `let` around
-- the worker call
--
--     main =
--         let z = Debug.log "rhs" 2 in
--         Platform.worker { .. update = \msg model -> .. z .. }
--
-- binds the instances of `z` that are asked for while its body is specialized (Spec.Expr specLet: its window, `sHoist`). A use in
-- `update` came after that and evaluated `z` at every update. So `beforeClose` makes the clones when such a window is about to
-- close and the worker call is in its scope: the use is then a captured variable, as for a value that is not polymorphic.


import Control.Monad (forM, when)
import Control.Monad.State.Strict (gets, modify')
import qualified Data.Map.Strict as Map
import qualified AST.Canonical as Can
import Firmiana.Mono.Class
import Firmiana.Mono.Ir
import qualified Reporting.Annotation as A

import qualified Firmiana.Mono.BrowserProgram as Browser
import Firmiana.Mono.Spec.Base (S(..), SM, SEnv(..), freshId, Ref(..))
import Firmiana.Mono.Spec.Keys (param)
import Firmiana.Mono.Spec.Resolve (resolve)


-- | the functions of Spec.Expr, which imports this module
data Ops =
  Ops
    { _specExpr :: SEnv -> Can.Expr -> SM MExpr
    , _wrapParams :: SEnv -> [(Can.Pattern, (String, Class))] -> MExpr -> SM MExpr
    , _appliedFn :: SEnv -> String -> Int -> Can.Expr -> SM CloneId
    , _isVarLike :: Can.Expr_ -> Bool
    , _drain :: SM ()
    }


-- | the arguments that `main`'s worker call gets after `init`; Nothing: the program has no worker
workerArgs :: Ops -> SM (Maybe [MExpr])
workerArgs ops =
  do  made <- gets sWorkerArgs
      pending <- gets sWorkerFields
      case (made, pending) of
        (Just args, _) -> return (Just args)
        (Nothing, Nothing) -> return Nothing
        (Nothing, Just (se, u, sb, view)) ->
          do  uc <- workerFn ops se "update" 2 u
              sc <- workerFn ops se "subscriptions" 1 sb
              -- DOM-b: a browser program's view, named by the kernel Browser.browserViewId (Firmiana.Mono.BrowserProgram); DOM-d: and an
              -- application's two URL functions, each by its kernel
              vcall <- forM view $ \(k, v) ->
                do  vc <- workerFn ops se (Browser.extraFieldName k) 1 v
                    return (MExpr CRef (MCall (MExpr CRef (MKernel k (Key []))) [MExpr CRef (MGlobal vc)]))
              let args = [MExpr CRef (MGlobal uc), MExpr CRef (MGlobal sc)] ++ vcall
              modify' (\st -> st { sWorkerArgs = Just args })
              _drain ops
              return (Just args)


-- | the window of these local values (their ids) is about to close: when the worker call is in their scope, its functions are cloned now
beforeClose :: Ops -> [String] -> SM ()
beforeClose ops dids =
  do  pending <- gets sWorkerFields
      case pending of
        Just (se, _, _, _) -> when (any (`Map.member` seLocals se) dids) (workerArgs ops >> return ())
        Nothing -> return ()


-- | a field of the worker as a function clone of `arity` parameters: a lambda of that many parameters is a clone of its own (like
-- `init`); a top level function of that arity is its clone; anything else (`always Sub.none`, a lambda that returns a lambda) is a
-- clone that applies the value (a closure call, so the model goes through the word ABI: correct, without the D-fx-3 guarantee)
workerFn :: Ops -> SEnv -> String -> Int -> Can.Expr -> SM CloneId
workerFn ops se name arity fieldExpr@(A.At region e) =
  case e of
    Can.Lambda pats body | length pats == arity ->
      do  fid <- freshId
          let se' = se { seClone = fid }
          ps <- forM (zip [0 :: Int ..] pats) (param se')
          body0 <- _specExpr ops se' body
          body' <- _wrapParams ops se' (zip pats ps) body0
          modify' (\st -> st { sDone = Map.insert fid (MDef fid name (Key []) Function ps (mRep body') (Just body') Nothing [] (Just (seClone se)) [] [] Nothing False Nothing Nothing) (sDone st) })
          return fid
    _ | _isVarLike ops e ->
          do  ref <- resolve se region e
              case ref of
                RClone c n False | n == arity -> return c
                _ -> _appliedFn ops se name arity fieldExpr
    _ -> _appliedFn ops se name arity fieldExpr
