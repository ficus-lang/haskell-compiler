{-# OPTIONS_GHC -Wall #-}
{-# LANGUAGE PatternGuards #-}
module Firmiana.Mono.Rc.MutateDrop
  ( rcMutateDrop
  )
  where


-- PERF-borrow, fault injection (`FIRMIANA_RC_MUTATE=dK`): a deliberate fault that tests Firmiana.Mono.RcCheck.
--
-- With the path rule more calls lend a part of a value that dies with the call (`Dict.get key model.table`, `get key left` with `left`
-- taken from a cell the caller owns). The pass writes
--
--     let r = f view in drop owner in r
--
-- The K-th fault moves the drop of the owner in front of the call: `drop owner in let r = f view in r`. The counts still balance, but `f`
-- reads a field of a value that may be free. The first script of PERF-BORROW.md made this fault in generated C. The checker must reject it.
--
-- A site is an owner dropped after the call of a known function and a borrowed argument of that call that is a view into it: a field of it, or a
-- pattern variable taken from it. (An argument that is the owner itself is not counted: rcMutate covers the drops.)


import Control.Monad.State.Strict (State, get, put, runState)
import qualified Data.Map.Strict as Map

import Firmiana.Mono.Borrow (viewRoot)
import Firmiana.Mono.Free (patBinders, refClass)
import Firmiana.Mono.Ir
import Firmiana.Mono.Rc.Mutate (descendRc)


-- | the program with the n-th fault; `Nothing` when there are not that many sites
rcMutateDrop :: Int -> MProgram -> Maybe MProgram
rcMutateDrop n program =
  let (clones', total) = runState (mapM mutDef (mpClones program)) 0
  in if total > n then Just program { mpClones = clones' } else Nothing
  where
    byId = Map.fromList [ (mdClone d, d) | d <- mpClones program ]
    hit :: State Int Bool
    hit = do { k <- get; put (k + 1); return (k == n) }
    mutDef d =
      case mdBody d of
        Nothing -> return d
        Just b -> do { b' <- mut Map.empty b; return d { mdBody = Just b' } }
    -- `from`: the scrutinee behind each pattern variable
    mut :: Map.Map String String -> MExpr -> State Int MExpr
    mut from e =
      case mNode e of
        MLetVal r call@(MExpr _ (MCall h args)) (MExpr dc (MDrop drops body)) ->
          do  args' <- mapM (mut from) args
              let call' = call { mNode = MCall h args' }
              let owners = [ o | o <- drops, any (viewOf from (fst o)) (lent h args) ]
              broken <- firstHit owners
              body' <- mut from body
              case broken of
                Nothing -> return e { mNode = MLetVal r call' (MExpr dc (MDrop drops body')) }
                Just o ->
                  let rest = filter ((/= fst o) . fst) drops
                  in return e { mNode = MDrop [o] (e { mNode = MLetVal r call' (if null rest then body' else MExpr dc (MDrop rest body')) }) }
        MCase s bs ->
          do  s' <- mut from s
              bs' <- mapM (\(p, b) -> do { b' <- mut (case mNode s of { MLocal x -> foldr (\(v, _) -> Map.insert v x) from (patBinders p); _ -> from }) b; return (p, b') }) bs
              return e { mNode = MCase s' bs' }
        _ -> do { node <- descendRc (mut from) (mNode e); return e { mNode = node } }
    firstHit [] = return Nothing
    firstHit (o : os) = do { h <- hit; rest <- firstHit os; return (if h then Just o else rest) }
    lent h args =
      case mNode h of
        MGlobal c | Just d <- Map.lookup c byId, mdKind d == Function, length args == length (mdParams d) ->
          [ a | (a, o, (_, pc)) <- zip3 args (paramOwns d) (mdParams d), o == Borrowed, refClass (mRep a), mRep a == pc ]
        _ -> []
    viewOf from owner a =
      case viewRoot a of
        Just x | x == owner -> case mNode a of { MLocal _ -> False; _ -> True }
               | otherwise -> behind from owner x
        Nothing -> False
    behind from owner x =
      case Map.lookup x from of
        Just y -> y == owner || behind (Map.delete x from) owner y
        Nothing -> False
