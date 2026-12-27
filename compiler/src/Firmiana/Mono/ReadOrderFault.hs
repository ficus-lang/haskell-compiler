{-# OPTIONS_GHC -Wall #-}
{-# LANGUAGE PatternGuards #-}
module Firmiana.Mono.ReadOrderFault
  ( readOrderFault
  , rcMutateRead
  )
  where


-- READ-ORDER, fault injection: deliberate faults that the checkers must reject (firmiana-tests/rccheck_faults.py).
--
-- `FIRMIANA_RC_MUTATE=oK`, the K-th fault in the result of Firmiana.Mono.ReadOrder, for Firmiana.Mono.ReadOrderCheck. Five for each moved read:
--
--   1. the read crashes (a call of `Debug.todo`);
--   2. the read calls `unsafeGet` with an index that no test covers, in a `let` of its own whose value is not used;
--   3. the read is of another variable;
--   4. the read is evaluated twice: the use has it again, and the `let` is not used;
--   5. the read is used in only one branch of an `if`.
--
-- And two at other places (NEST-1):
--
--   6. a read that follows the binding of its variable (a `let`, a match with one branch) is moved in front of that too: with the read put
--      back the program is the one before, only the names tell;
--   7. an evaluation that is not that of a variable or a path is left out (`MSeq a b` becomes `b`).
--
-- `FIRMIANA_RC_MUTATE=qK`, the K-th fault in the program with counts, for Firmiana.Mono.RcCheck: a moved read goes back to its place, after the
-- operand that now takes the last count of the value. The checker must see a read of a value that is not alive. (Were the program accepted,
-- the value would still have a count there, and moving the read would have gained nothing.) A read of a number that the leaf split took out
-- of its record has no value behind it that could be dead: it is not counted.


import Control.Monad.State.Strict (State, get, put, runState)
import qualified Data.Map.Strict as Map

import Firmiana.Mono.Class
import Firmiana.Mono.Free (patBinders, refClass)
import Firmiana.Mono.Ir
import Firmiana.Mono.IterState (mapNode)
import Firmiana.Mono.Kernel (vectorKernelId)
import Firmiana.Mono.Rc.Mutate (descendRc)
import Firmiana.Mono.ReadOrderBase (isReadName)


hit :: Int -> State Int Bool
hit n = do { k <- get; put (k + 1); return (k == n) }


-- | the changed clones with the n-th fault; `Nothing` when there are not that many
readOrderFault :: Int -> Map.Map CloneId MDef -> Maybe (Map.Map CloneId MDef)
readOrderFault n changed =
  let (ds, total) = runState (mapM mutDef (Map.elems changed)) 0
  in if total > n then Just (Map.fromList [ (mdClone d, d) | d <- ds ]) else Nothing
  where
    mutDef d =
      case mdBody d of
        Nothing -> return d
        Just b -> do { b' <- mut b; return d { mdBody = Just b' } }
    mut :: MExpr -> State Int MExpr
    mut e =
      case mNode e of
        MLetVal x r b | isReadName x ->
          do  crash <- hit n
              unguarded <- hit n
              other <- hit n
              twice <- hit n
              branch <- hit n
              b' <- mut b
              let use = MExpr (mRep r) (MLocal x)
              return e { mNode =
                if crash then MLetVal x (MExpr (mRep r) (MCall (MExpr CRef (MKernel "elm/core:Debug.todo" (Key []))) [MExpr CRef (MLit (LString "fault"))])) b'
                else if unguarded then MLetVal x (MExpr (mRep r) (MLetVal "unused" (unguardedGet r) r)) b'
                else if other then MLetVal x (renamed r) b'
                else if twice then MLetVal x r (replace x r b')
                else if branch then MLetVal x r (replace x (MExpr (mRep r) (MIf [(MExpr CEnum (MCtor "True" 1 (Key [])), use)] r)) b')
                else MLetVal x r b' }
        MLetVal y v b | MLetVal x r b2 <- mNode b, isReadName x, y `elem` names r ->
          do  before <- hit n
              if before then return e { mNode = MLetVal x r e { mNode = MLetVal y v b2 } } else deeper e
        MCase s [(p, b)] | MLetVal x r b2 <- mNode b, isReadName x, any (`elem` names r) (map fst (patBinders p)) ->
          do  before <- hit n
              if before then return e { mNode = MLetVal x r e { mNode = MCase s [(p, b2)] } } else deeper e
        MSeq _ b ->
          do  left <- hit n
              if left then return b else deeper e
        _ -> deeper e
    deeper e = do { node <- descendRc mut (mNode e); return e { mNode = node } }
    names r = [ v | MLocal v <- map mNode (locals r) ]


-- the element 0 of a vector that the read names, without a test
unguardedGet :: MExpr -> MExpr
unguardedGet r =
  MExpr CI64 (MCall (MExpr CRef (MKernel (vectorKernelId "unsafeGet") (Key [ByType (TyCon "elm/core:Basics.Int" [])])))
                    (MExpr CI64 (MLit (LInt 0)) : take 1 (locals r)))


locals :: MExpr -> [MExpr]
locals e =
  case mNode e of
    MLocal _ -> [e]
    _ -> concatMap locals (children e)


renamed :: MExpr -> MExpr
renamed e =
  case mNode e of
    MLocal n -> e { mNode = MLocal (n ++ "_other") }
    _ -> e { mNode = mapNode renamed (mNode e) }


replace :: String -> MExpr -> MExpr -> MExpr
replace x r e =
  case mNode e of
    MLocal n | n == x -> r
    _ -> e { mNode = mapNode (replace x r) (mNode e) }


-- | the counted program with the n-th moved read back at its place; `Nothing` when there are not that many
rcMutateRead :: Int -> MProgram -> Maybe MProgram
rcMutateRead n program =
  let (clones', total) = runState (mapM mutDef (mpClones program)) 0
  in if total > n then Just program { mpClones = clones' } else Nothing
  where
    mutDef d =
      case mdBody d of
        Nothing -> return d
        Just b -> do { b' <- mut b; return d { mdBody = Just b' } }
    mut :: MExpr -> State Int MExpr
    mut e =
      case mNode e of
        MLetVal x r b | isReadName x, any (refClass . mRep) (locals r) ->
          do  back <- hit n
              b' <- mut b
              return (if back then replace x r b' else e { mNode = MLetVal x r b' })
        _ -> do { node <- descendRc mut (mNode e); return e { mNode = node } }
