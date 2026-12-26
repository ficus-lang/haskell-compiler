{-# OPTIONS_GHC -Wall #-}
{-# LANGUAGE PatternGuards #-}
module Firmiana.Mono.Rc.MutateToken
  ( rcMutateToken
  )
  where


-- Firmiana.Mono.Rc, REUSE-2 slice 2f: faults in the tokens that go to a callee (Firmiana.Mono.Rc.TokenCall), which Firmiana.Mono.RcCheck must
-- refuse (`FIRMIANA_RC_MUTATE=fK`).


import Control.Monad.State.Strict (State, get, put, runState)
import qualified Data.Map.Strict as Map

import Firmiana.Mono.Ir

import Firmiana.Mono.Rc.Mutate (descendRc)


-- | the K-th fault. At each call that passes a token:
--   1. the call does not get the token (the cell leaks, and the parameter has no value);
--   2. the token is freed before the call, and passed too;
--   3. the call goes to a function without a token parameter of that size class: the callee's other copy, or a clone of another program part.
-- In each function with a token parameter:
--   4. the size class of the parameter is another one than that of the cells the callers give (a cell too small for the object);
--   5. the parameter is freed at the start of the body, and used too.
rcMutateToken :: Int -> MProgram -> Maybe MProgram
rcMutateToken n program =
  let (clones', total) = runState (mapM mutDef (mpClones program)) 0
  in if total > n then Just program { mpClones = clones' } else Nothing
  where
    tokenOf = Map.fromList [ (mdClone d, t) | d <- mpClones program, Just t <- [mdToken d] ]
    hit :: State Int Bool
    hit = do { k <- get; put (k + 1); return (k == n) }
    mutDef d =
      case mdBody d of
        Nothing -> return d
        Just b ->
          do  b' <- mut b
              case mdToken d of
                Nothing -> return d { mdBody = Just b' }
                Just (t, k) ->
                  do  smaller <- hit
                      twice <- hit
                      return d { mdToken = Just (t, if smaller then k - 1 else k)
                               , mdBody = Just (if twice then b' { mNode = MFreeTok t b' } else b') }
    mut :: MExpr -> State Int MExpr
    mut e =
      case mNode e of
        MReuse t kept x | passes x ->
          do  without <- hit
              before <- hit
              other <- hit
              x' <- mut x
              return (if without then x' else
                      if before then e { mNode = MFreeTok t e { mNode = MReuse t kept x' } } else
                      if other then e { mNode = MReuse t kept (elsewhere x') } else e { mNode = MReuse t kept x' })
        node -> do { node' <- descendRc mut node; return e { mNode = node' } }
    passes x =
      case mNode x of
        MCall h _ -> case mNode h of { MGlobal c -> Map.member c tokenOf; _ -> False }
        _ -> False
    elsewhere x =
      case mNode x of
        MCall h args | c : _ <- [ mdClone d | d <- mpClones program, mdToken d == Nothing, length (mdParams d) == length args ] -> x { mNode = MCall h { mNode = MGlobal c } args }
        MCall h _ -> x { mNode = MCall h { mNode = MGlobal (CloneId (-1)) } [] }
        _ -> x
