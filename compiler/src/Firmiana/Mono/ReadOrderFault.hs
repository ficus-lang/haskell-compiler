{-# OPTIONS_GHC -Wall #-}
{-# LANGUAGE PatternGuards #-}
module Firmiana.Mono.ReadOrderFault
  ( readOrderFault
  , rcMutateRead
  )
  where


-- READ-ORDER, fault injection: deliberate faults that the checkers must reject (firmiana-tests/rccheck_faults.py).
--
-- `FIRMIANA_RC_MUTATE=oK`, the K-th fault in the result of Firmiana.Mono.ReadOrder, for Firmiana.Mono.ReadOrderCheck. For each moved read:
--
--   1. the read crashes (a call of `Debug.todo`);
--   2. the read calls `unsafeGet` with an index that no test covers, in a `let` of its own whose value is not used;
--   3. the read is of another variable;
--   4. the read is evaluated twice: the use has it again, and the `let` is not used;
--   5. the read is used in only one branch of an `if`;
--   8. (a read that has an earlier one in it) it reads itself in the place of that one;
--   9. (a read that a later one has in it) that later read is moved in front of it, over the binding of what it reads: the wrong order.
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
-- of its record has no value behind it that could be dead: it is not counted. Nor is a read whose use is in another moved read: it goes
-- back in front of the operand all the same. Nor is a read of a variable that only names a top level value (Firmiana.Mono.Rc.ConstLet).


import Control.Monad.State.Strict (State, get, put, runState)
import qualified Data.Map.Strict as Map
import qualified Data.Set as Set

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
              itself <- if any isReadName (names r) then hit n else return False
              let later = pulled x b
              order <- if null later then return False else hit n
              b' <- mut b
              let use = MExpr (mRep r) (MLocal x)
              return e { mNode =
                if crash then MLetVal x (MExpr (mRep r) (MCall (MExpr CRef (MKernel "elm/core:Debug.todo" (Key []))) [MExpr CRef (MLit (LString "fault"))])) b'
                else if unguarded then MLetVal x (MExpr (mRep r) (MLetVal "unused" (unguardedGet r) r)) b'
                else if other then MLetVal x (renamed r) b'
                else if twice then MLetVal x r (replace x r b')
                else if itself then MLetVal x (selfRead x r) b'
                else if order then case later of { (y, ry, b1) : _ -> MLetVal y ry e { mNode = MLetVal x r b1 }; [] -> MLetVal x r b' }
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


names :: MExpr -> [String]
names r = [ v | MLocal v <- map mNode (locals r) ]


-- | the moved reads that have x in them, each with the expression without its `let`
pulled :: String -> MExpr -> [(String, MExpr, MExpr)]
pulled x e =
  case mNode e of
    MLetVal y r b
      | isReadName y, x `elem` names r -> [(y, r, b)]
      | otherwise -> [ (z, rz, e { mNode = MLetVal y r b1 }) | (z, rz, b1) <- pulled x b ]
    _ -> []


-- the read with its own name for the earlier reads in it
selfRead :: String -> MExpr -> MExpr
selfRead x e =
  case mNode e of
    MLocal n | isReadName n -> e { mNode = MLocal x }
    _ -> e { mNode = mapNode (selfRead x) (mNode e) }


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
        Just b -> do { b' <- mut (constants b) b; return d { mdBody = Just b' } }
    -- INLINE-1: the variables that only name a top level value: no use consumes it, so a read of one may stand anywhere
    constants e =
      Set.unions ((case mNode e of { MLetVal x (MExpr _ (MGlobal _)) _ -> Set.singleton x; _ -> Set.empty }) : map constants (children e))
    mut :: Set.Set String -> MExpr -> State Int MExpr
    mut cs e =
      case mNode e of
        MLetVal x r b | isReadName x, or [ refClass (mRep l) | l@(MExpr _ (MLocal y)) <- locals r, not (Set.member y cs) ], not (inRead x b) ->
          do  back <- hit n
              b' <- mut cs b
              return (if back then replace x r b' else e { mNode = MLetVal x r b' })
        _ -> do { node <- descendRc (mut cs) (mNode e); return e { mNode = node } }
    inRead x e =
      case mNode e of
        MLetVal y r b | isReadName y -> x `elem` names r || inRead x b
        _ -> any (inRead x) (children e)
