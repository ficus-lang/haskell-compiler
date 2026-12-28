{-# OPTIONS_GHC -Wall #-}
{-# LANGUAGE PatternGuards #-}
module Firmiana.Mono.Rc.MutateGrow
  ( rcMutateGrow
  )
  where


-- STR-4, fault injection (`FIRMIANA_RC_MUTATE=bK`): the K-th fault in a `++` that consumes an operand (Firmiana.Mono.Rc.StrGrow), which
-- Firmiana.Mono.RcCheck must reject. Per call, in this order:
--   1. the call borrows both operands: the count of the consumed one is lost (a leak);
--   2. (one operand consumed) the call consumes the other one instead: a leak, and a count that the caller did not give;
--   3. (one operand consumed, the other a variable or a field) the call consumes both;
--   4. for each consumed operand that is a variable: it is dropped after the call too (a double free);
--   5. (one operand consumed, a variable) the other operand is that variable: read after its count is gone.
--
-- 5 is no fault when the variable is a pattern variable whose owner is still alive after the call: it can then be read without a count
-- (RcCheck.isReadable), and the mutated program is correct (known15). So the traversal carries what holds each variable (`Holder`) and the
-- names that are used after an expression, drops included. As in RcCheck, the parts of a call are taken in order: of the earlier
-- arguments only the borrowed ones are read again.


import Control.Monad.State.Strict (State, get, put, runState)
import qualified Data.Map.Strict as Map
import qualified Data.Set as Set
import Firmiana.Mono.Class
import Firmiana.Mono.Free (captures, patBinders)
import Firmiana.Mono.Ir
import Firmiana.Mono.Kernel (kernelSig)
import Firmiana.Mono.Rc.Mutate (descendRc)
import Firmiana.Mono.StrAppend (strGrowKernel, strGrowLetters)


-- | what keeps a local variable readable: its own count alone, or (a view) something else: the variable that it looks into, or
-- `Nothing` when that lives through the whole function (a borrowed parameter or capture, a constant)
data Holder
  = Counted
  | Looks (Maybe String)


-- | the program with the n-th fault; `Nothing` when there are not that many
rcMutateGrow :: Int -> MProgram -> Maybe MProgram
rcMutateGrow n program =
  let (clones', total) = runState (mapM mutDef (mpClones program)) 0
  in if total > n then Just program { mpClones = clones' } else Nothing
  where
    caps = captures (mpClones program)
    values = Set.fromList [ mdClone d | d <- mpClones program, mdKind d == Value ]
    mutDef d =
      case mdBody d of
        Nothing -> return d
        Just b ->
          do  let params = [ (v, if o == Owned then Counted else Looks Nothing) | ((v, _), o) <- zip (mdParams d) (paramOwns d) ]
                  captured = [ (v, if mdCapsOwned d then Counted else Looks Nothing) | (v, _) <- Map.findWithDefault [] (mdClone d) caps ]
              b' <- mut (Map.fromList (params ++ captured)) Set.empty b
              return d { mdBody = Just b' }
    -- the local names that an expression uses, those of its dups and drops included
    uses :: MExpr -> Set.Set String
    uses e =
      case mNode e of
        MLocal v -> Set.singleton v
        MGlobal c -> Set.fromList (map fst (Map.findWithDefault [] c caps))
        MDup vs b -> Set.union (Set.fromList (map fst vs)) (uses b)
        MDrop vs b -> Set.union (Set.fromList (map fst vs)) (uses b)
        MSpec v _ _ _ b -> Set.insert v (uses b)
        MUnpack v _ _ b -> Set.insert v (uses b)
        _ -> Set.unions (map uses (children e))
    -- `env`: what holds each variable; `after`: the names used by what runs after `e`
    mut :: Map.Map String Holder -> Set.Set String -> MExpr -> State Int MExpr
    mut env after e =
      case mNode e of
        MCall h [a, b] | MKernel name key <- mNode h, Just (l, r) <- strGrowLetters name ->
          do  (a', b') <- both <$> inTurn [not l, not r] Set.empty [a, b]
              let kernel k = h { mNode = k }
                  call k x y = e { mNode = MCall (kernel k) [x, y] }
                  plain = call (MKernel "elm/core:Basics.append" (Key [ByApp AStr])) a' b'
                  other x y = maybe [] (\k -> [call (MKernel k key) a' b']) (strGrowKernel x y)
                  again = [ dropAfter v (call (MKernel name key) a' b') | (True, x) <- [(l, a'), (r, b')], Just v <- [local x] ]
                  twice = [ if l then call (MKernel name key) a' x else call (MKernel name key) x b' | l /= r, let x = if l then a' else b', Just (v, _) <- [local x], not (ownerLives v) ]
                  alive v = Set.member v after || ownerLives v
                  ownerLives v = case Map.lookup v env of { Just (Looks root) -> maybe True alive root; _ -> False }
              pick ([plain] ++ (if l /= r then other r l ++ (if counted (if l then b' else a') then other True True else []) else []) ++ again ++ twice) (call (MKernel name key) a' b')
        MCall h args ->
          do  h' <- mut env (Set.union after (Set.unions (map uses args))) h
              args' <- inTurn (borrows h (length args)) (uses h) args
              return e { mNode = MCall h' args' }
        MRecord fs -> do { xs <- inTurn [] Set.empty (map snd fs); return e { mNode = MRecord (zip (map fst fs) xs) } }
        MTuple xs -> do { xs' <- inTurn [] Set.empty xs; return e { mNode = MTuple xs' } }
        MList xs -> do { xs' <- inTurn [] Set.empty xs; return e { mNode = MList xs' } }
        MLetVal v x b ->
          do  x' <- mut env (Set.union after (uses b)) x
              let holder = case mNode x of { MGlobal c | Set.member c values -> Looks Nothing; _ -> Counted }
              b' <- mut (Map.insert v holder env) after b
              return e { mNode = MLetVal v x' b' }
        MSeq x y -> do { x' <- mut env (Set.union after (uses y)) x; y' <- mut env after y; return e { mNode = MSeq x' y' } }
        MIf bs final ->
          do  let chain [] = return []
                  chain ((c, b) : rest) =
                    do  let later = Set.unions (uses b : uses final : [ Set.union (uses c2) (uses b2) | (c2, b2) <- rest ])
                        c' <- mut env (Set.union after later) c
                        b' <- mut env after b
                        ((c', b') :) <$> chain rest
              bs' <- chain bs
              final' <- mut env after final
              return e { mNode = MIf bs' final' }
        MCase sc bs ->
          do  sc' <- mut env (Set.union after (Set.unions (map (uses . snd) bs))) sc
              let root = case mNode sc of { MLocal v -> Just v; _ -> Nothing }
                  branch (p, b) = (,) p <$> mut (Map.union (Map.fromList [ (v, Looks root) | (v, _) <- patBinders p ]) env) after b
              bs' <- mapM branch bs
              return e { mNode = MCase sc' bs' }
        MSpec v fcs bs token b -> do { b' <- mut (owning [ w | (w, _, _) <- bs ]) after b; return e { mNode = MSpec v fcs bs token b' } }
        MUnpack v c bs b -> do { b' <- mut (owning [ w | (w, _, _) <- bs ]) after b; return e { mNode = MUnpack v c bs b' } }
        node -> do { node' <- descendRc (mut env after) node; return e { mNode = node' } }
      where
        -- parts evaluated in order; `borrowed` says which are read again when all are there, `more` what is read then besides
        inTurn borrowed more xs =
          sequence [ mut env (Set.unions (after : more : [ uses y | (j, y, b) <- parts, j > i || (j < i && b && named y) ])) x | (i, x, _) <- parts ]
          where parts = zip3 [0 :: Int ..] xs (borrowed ++ repeat False)
        named y = case mNode y of { MLocal _ -> True; MAccess {} -> True; _ -> False }
        both xs = case xs of { [x, y] -> (x, y); _ -> error "MutateGrow: two arguments" }
        owning vs = Map.union (Map.fromList [ (v, Counted) | v <- vs ]) env
    functions = Map.fromList [ (mdClone d, d) | d <- mpClones program, mdKind d == Function ]
    borrows h count =
      case mNode h of
        MKernel name key -> maybe [] (map (/= 'o')) (kernelSig name key)
        MGlobal c | Just d <- Map.lookup c functions, count == length (mdParams d) -> map (== Borrowed) (paramOwns d)
        _ -> []
    pick :: [MExpr] -> MExpr -> State Int MExpr
    pick faults good =
      do  k <- get
          put (k + length faults)
          return (if n >= k && n < k + length faults then faults !! (n - k) else good)
    -- a literal or a global may be given to a consuming call: it has no count to lose
    counted x = case mNode x of { MLocal _ -> True; MAccess {} -> True; _ -> False }
    local x = case mNode x of { MLocal v -> Just (v, mRep x); _ -> Nothing }
    dropAfter v x = MExpr (mRep x) (MLetVal "_grow" x (MExpr (mRep x) (MDrop [v] (MExpr (mRep x) (MLocal "_grow")))))
