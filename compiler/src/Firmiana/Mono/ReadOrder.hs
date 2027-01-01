{-# OPTIONS_GHC -Wall #-}
{-# LANGUAGE PatternGuards #-}
module Firmiana.Mono.ReadOrder
  ( readOrderOn
  , readOrder
  , readOrderStats
  )
  where


-- READ-ORDER (docs/notes/READ-ORDER.md): the reads of a value before the use that consumes it, within one expression.
--
--     ( Vector.push x v, Vector.length v )
--
-- The operands are evaluated from left to right, so `v` is still needed at the push: the Rc pass gives the push a count of its own, the
-- vector has two owners and is copied. Here, before the counts are inserted, the read becomes a `let` around the expression:
--
--     let _ro0 = Vector.length v in ( Vector.push x v, _ro0 )
--
-- and the push is the last use of `v`: in place. The rule, for the operands e1 .. en of one call, constructor, tuple, record or list:
--
--   * an operand ei consumes a value `p`: an owned variable, or a field of one (`ownedVars` of Firmiana.Mono.Borrow, fields told apart);
--   * nothing after the expression needs `p`, and no other operand holds it until the call (then it is shared at ei in any case);
--   * every use of `p` in the operands after ei is a READ that can be moved: evaluated whenever the operand is (never a branch of an `if`
--     or `case`, nor the second operand of `&&`), without consuming `p`, and `total`: no crash, no endless loop, no effect, no Debug, no
--     mutable cell. If one use of `p` is not, nothing moves: the count would be there anyway.
--
-- What moves is the smallest part of the operand that reads `p`: `length v` of `VarId (length v + 1)`, but the whole
-- `if 0 <= i && i < length v then Just (unsafeGet i v) else Nothing` of an inlined `Vector.get`: `unsafeGet` moves only inside its own
-- test. A read that is only a field of a record (`m.count`) moves with others but is no reason to move: the leaf split (Firmiana.Mono.LeafSplit)
-- takes the record apart. A call of a function moves when its whole body is total (`Vector.get` as a function).
--
-- The output cannot change: the values are immutable and a read that cannot fail gives the same value earlier. Nothing is computed that
-- was not computed before. Firmiana.Mono.ReadOrderCheck checks both, with its own idea of `total`, by putting every read back and comparing
-- with the program as it was; Firmiana.Mono.RcCheck then checks the counts of the moved reads like any others.
-- Runs in Firmiana.Mono.Rc.Top, after the borrow inference (it asks which arguments are consumed) and before the walk.
-- NEST-1 (Firmiana.Mono.NestRead): the fields next to a record in a box, and the reads after a `let`, with this walk.
-- FIRMIANA_NO_READORDER=1 turns all of it off; FIRMIANA_READORDER_STATS=1 prints the clones with moved reads.


import Control.Monad.State.Strict (State, get, put, runState)
import qualified Data.Map.Strict as Map
import qualified Data.Set as Set
import System.Environment (lookupEnv)
import System.IO.Unsafe (unsafePerformIO)

import Firmiana.Mono.Borrow (OwnCtx, viewRoot)
import Firmiana.Mono.Class
import Firmiana.Mono.Free (freeVars, patBinders)
import Firmiana.Mono.Ir
import Firmiana.Mono.NestRead (letReadOn, letReads, nestReadOn, nested, operandReads, plainRead, withoutAliases, worth)
import Firmiana.Mono.ReadOrderBase


{-# NOINLINE readOrderOn #-}
-- | on unless `FIRMIANA_NO_READORDER=1` (the C is then that of the compiler before this rule, byte for byte)
readOrderOn :: Bool
readOrderOn = unsafePerformIO (fmap (/= Just "1") (lookupEnv "FIRMIANA_NO_READORDER"))


-- | a line for each clone with moved reads (FIRMIANA_READORDER_STATS=1)
readOrderStats :: MProgram -> [String]
readOrderStats program =
  [ mdName d ++ " " ++ show k | d <- mpClones program, Just b <- [mdBody d], let k = count b, k > 0 ]
  where
    count :: MExpr -> Int
    count e = (case mNode e of { MLetVal x _ _ | isReadName x -> 1; _ -> 0 }) + sum (map count (children e))


-- | the clones in which reads were moved, with their new body (the caller keeps every other clone as it is). The clones have their
-- borrow inference (`mdOwn`); `root` (the `main` value) is left alone, as in the Rc pass
readOrder :: Maybe CloneId -> Map.Map CloneId [(String, Class)] -> OwnCtx -> [MDef] -> Map.Map CloneId MDef
readOrder root caps own clones =
  Map.fromList
    [ (mdClone d, d { mdBody = Just (keepCaptured caps (mdClone d) b') })
    | d <- clones, Just (mdClone d) /= root, Just b <- [mdBody d], worth fx b
    , let (b', n) = runState (order fx (ownedAtEntry d) [] (if nested fx b then withoutAliases fx b else b)) 0, n > 0 || (fxLets fx && drops b) ]
  where
    values = Set.fromList [ mdClone d | d <- clones, mdKind d == Value ]
    functions = [ (mdClone d, b) | d <- clones, mdKind d == Function, null (Map.findWithDefault [] (mdClone d) caps), Just b <- [mdBody d] ]
    -- two rounds: a total function may call total functions that call none
    fx0 = Fx caps own values Set.empty Set.empty nestReadOn letReadOn
    fx1 = widen fx0
    fx = widen fx1
    drops b = plainRead b || any drops (children b)
    widen f =
      let ts = [ (c, b) | (c, b) <- functions, total f [] b ]
      in f { fxTotal = Set.fromList (map fst ts), fxReaders = Set.fromList [ c | (c, b) <- ts, reads_ f b ] }
    ownedAtEntry d =
      Map.fromList ([ (n, Nothing) | ((n, _), o) <- zip (mdParams d) (paramOwns d), o == Owned ]
                    ++ (if mdCapsOwned d then [ (n, Nothing) | (n, _) <- Map.findWithDefault [] (mdClone d) caps ] else []))


-- | FIX-PVSCOPE: a captured variable of a lifted function whose last use went with an evaluation for nothing (`MSeq r b` is `b`: the update
-- `{ r | .. }` of every field, Firmiana.Mono.NestRead) gets one in front of the body. The function must capture what it captured: the counts
-- at its closures are inserted for these variables, and its twin may still pass the variable on. Firmiana.Mono.ReadOrderCheck checks it
keepCaptured :: Map.Map CloneId [(String, Class)] -> CloneId -> MExpr -> MExpr
keepCaptured caps clone b =
  case Map.findWithDefault [] clone caps of
    [] -> b
    held -> let used = freeVars caps b
            in foldr (\(n, c) e -> MExpr (mRep e) (MSeq (MExpr c (MLocal n)) e)) b [ x | x@(n, _) <- held, Map.notMember n used ]


-- THE WALK

-- | `later`: what is evaluated after the expression, or uses its variables then
-- What is not `worth` it stays as it is. A `let` is not asked: its parts are, and a chain of them would be walked once for each
order :: Fx -> Env -> [MExpr] -> MExpr -> State Int MExpr
order fx env later e
  | not (isLet || worth fx e) = return e
  | otherwise =
      do  n <- get
          case letReads fx env later n e of
            (_, [], _) -> parts fx env later e
            (n', binds, e') -> do { put n'; e'' <- parts fx (foldr (\(x, _) m -> Map.insert x Nothing m) env binds) later e'; return (around binds e'') }
  where
    isLet = case mNode e of { MLetVal _ _ _ -> True; _ -> False }


-- | the expression inside the `let`s of the moved reads
around :: [(String, MExpr)] -> MExpr -> MExpr
around binds e = foldr (\(x, r) b -> MExpr (mRep e) (MLetVal x r b)) e binds


parts :: Fx -> Env -> [MExpr] -> MExpr -> State Int MExpr
parts fx env later e =
      case mNode e of
        MCall h [a, b] | isLazy h ->
          do  a' <- order fx env (b : later) a
              b' <- order fx env later b
              return e { mNode = MCall h [a', b'] }
        MCall h args -> operands (h : later) args (MCall h)
        MTuple xs -> operands later xs MTuple
        MList xs -> operands later xs MList
        MRecord fs -> operands later (map snd fs) (\xs -> MRecord (zip (map fst fs) xs))
        MAccess r f i ->
          do  r' <- order fx env later r
              return e { mNode = MAccess r' f i }
        MIf bs f ->
          do  (bs', f') <- conditions bs f
              return e { mNode = MIf bs' f' }
        MLetVal x v b ->
          do  v' <- order fx env (b : later) v
              b' <- order fx (Map.insert x (viewRoot v) env) later b
              return e { mNode = MLetVal x v' b' }
        MSeq a b ->
          do  a' <- order fx env (b : later) a
              b' <- order fx env later b
              return e { mNode = MSeq a' b' }
        MCase s bs ->
          do  s' <- order fx env (map snd bs ++ later) s
              bs' <- mapM (\(p, b) -> do { b' <- order fx (inBranch s p) later b; return (p, b') }) bs
              return e { mNode = MCase s' bs' }
        _ -> return e
  where
    conditions [] f = do { f' <- order fx env later f; return ([], f') }
    conditions ((c, b) : rest) f =
      do  c' <- order fx env (b : f : concat [ [x, y] | (x, y) <- rest ] ++ later) c
          b' <- order fx env later b
          (rest', f') <- conditions rest f
          return ((c', b') : rest', f')
    -- a pattern variable owns a count when what is matched does
    inBranch s p =
      let names = map fst (patBinders p)
          add parent = foldr (\n m -> Map.insert n parent m) env names
      in case viewRoot s of
           Just r | Map.member r env -> add (Just r)
                  | otherwise -> foldr Map.delete env names
           Nothing -> add Nothing
    operands after xs build =
      do  n <- get
          let whole ys = e { mNode = build ys }
              (n1, binds, xs1) = moveReads fx env whole after n xs
              (n2, more, xs2) = operandReads fx env whole after n1 xs1
          put n2
          ys <- inOrder (foldr (\(x, _) m -> Map.insert x Nothing m) env more) after xs2 xs2
          return (around (binds ++ more) (whole ys))
    -- each operand: after it come the other operands, and those that are used as they are
    inOrder _ _ _ [] = return []
    inOrder scope after held (x : rest) =
      do  x' <- order fx scope (rest ++ filter heldBy held ++ after) x
          rest' <- inOrder scope after held rest
          return (x' : rest')


-- ONE LIST OF OPERANDS

-- | the reads to move in front of the operands, in order, with the name of each, and the operands without them; `n` is the next free
-- number, `whole` makes the expression from its operands
moveReads :: Fx -> Env -> ([MExpr] -> MExpr) -> [MExpr] -> Int -> [MExpr] -> (Int, [(String, MExpr)], [MExpr])
moveReads fx env whole after n xs
  | not (any (reads_ fx) (drop 1 xs)) = (n, [], xs)
  | otherwise =
      case attempts [] xs of
        Just (n1, binds, xs1) ->
          let (n2, more, xs2) = moveReads fx env whole after n1 xs1
          in (n2, binds ++ more, xs2)
        Nothing -> (n, [], xs)
  where
    -- the first operand that consumes a place whose later uses can all be moved (`before`: the operands before it, the last one first)
    attempts _ [] = Nothing
    attempts before (x : rest)
      | not (any (reads_ fx) rest) = Nothing
      | otherwise =
          case firstJust [ attempt before rest p | p <- consumedAt fx whole (reverse before) x rest, any (uses fx p) rest ] of
            Just (n1, binds, rest') -> Just (n1, binds, reverse before ++ x : rest')
            Nothing -> attempts (x : before) rest
    attempt before rest p
      | not (dies (before ++ rest) rest p) = Nothing
      | otherwise =
          case moveAll fx p n rest of
            Just (n1, binds, rest') | any (\(_, r) -> viewRoot r == Nothing) binds -> Just (n1, binds, rest')
            _ -> Nothing
    -- without the reads the operand has the last use of the place
    dies others rest p = not (any (\o -> heldBy o && uses fx p o) others) && diesAfter fx env after rest p


moveAll :: Fx -> Place -> Int -> [MExpr] -> Maybe (Int, [(String, MExpr)], [MExpr])
moveAll fx p n xs =
  case xs of
    [] -> Just (n, [], [])
    x : rest ->
      case move fx p n x of
        Nothing -> Nothing
        Just (n1, binds, x') ->
          case moveAll fx p n1 rest of
            Nothing -> Nothing
            Just (n2, more, rest') -> Just (n2, binds ++ more, x' : rest')


-- | the expression without its uses of the place, each a read with a name of its own; Nothing when one of them cannot be moved
move :: Fx -> Place -> Int -> MExpr -> Maybe (Int, [(String, MExpr)], MExpr)
move fx p n e
  | not (uses fx p e) = Just (n, [], e)
  | otherwise =
      case mNode e of
        MCall h args
          | uses fx p h -> Nothing
          | isLazy h -> case args of
              a : rest | not (any (uses fx p) rest) -> within a (\a' -> MCall h (a' : rest))
              _ -> whole
          | any (\a -> heldBy a && uses fx p a) args -> whole
          | otherwise -> each args (MCall h)
        MTuple xs -> each xs MTuple
        MList xs -> each xs MList
        MRecord fs -> each (map snd fs) (\xs -> MRecord (zip (map fst fs) xs))
        MAccess r f i | viewRoot e == Nothing -> within r (\r' -> MAccess r' f i)
        MIf ((c, b) : rest) f | not (any (uses fx p) (b : f : concat [ [x, y] | (x, y) <- rest ])) -> within c (\c' -> MIf ((c', b) : rest) f)
        MCase s bs | viewRoot s == Nothing, not (any (uses fx p . snd) bs) -> within s (\s' -> MCase s' bs)
        MLetVal x v b | not (uses fx p b) -> within v (\v' -> MLetVal x v' b)
        _ -> whole
  where
    each xs build = fmap (\(n1, binds, xs') -> (n1, binds, e { mNode = build xs' })) (moveAll fx p n xs)
    within x build = fmap (\(n1, binds, x') -> (n1, binds, e { mNode = build x' })) (move fx p n x)
    whole
      | heldBy e || not (total fx [] e) || any (overlap p) (consumed fx e) = Nothing
      | otherwise = Just (n + 1, [(readName n, e)], e { mNode = MLocal (readName n) })


