{-# OPTIONS_GHC -Wall #-}
{-# LANGUAGE PatternGuards #-}
module Firmiana.Mono.ReadOrder
  ( readOrderOn
  , readOrder
  , readName
  , isReadName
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
-- FIRMIANA_NO_READORDER=1 turns it off; FIRMIANA_READORDER_STATS=1 prints the clones with moved reads.


import Control.Monad.State.Strict (State, get, put, runState)
import qualified Data.List as List
import qualified Data.Map.Strict as Map
import qualified Data.Set as Set
import System.Environment (lookupEnv)
import System.IO.Unsafe (unsafePerformIO)

import Firmiana.Mono.Borrow (OwnCtx, ownedVars, viewRoot)
import Firmiana.Mono.Class
import Firmiana.Mono.Free (freeVars, patBinders, refClass)
import Firmiana.Mono.Ir
import Firmiana.Mono.IterState (mapNode)
import Firmiana.Mono.Kernel (vectorKernelId)
import qualified Firmiana.Mono.Sized as Sized


{-# NOINLINE readOrderOn #-}
-- | on unless `FIRMIANA_NO_READORDER=1` (the C is then that of the compiler before this rule, byte for byte)
readOrderOn :: Bool
readOrderOn = unsafePerformIO (fmap (/= Just "1") (lookupEnv "FIRMIANA_NO_READORDER"))


-- | the variable of the n-th read that is moved in a clone
readName :: Int -> String
readName n = "_ro" ++ show n


isReadName :: String -> Bool
isReadName = List.isPrefixOf "_ro"


-- | a line for each clone with moved reads (FIRMIANA_READORDER_STATS=1)
readOrderStats :: MProgram -> [String]
readOrderStats program =
  [ mdName d ++ " " ++ show k | d <- mpClones program, Just b <- [mdBody d], let k = count b, k > 0 ]
  where
    count :: MExpr -> Int
    count e = (case mNode e of { MLetVal x _ _ | isReadName x -> 1; _ -> 0 }) + sum (map count (children e))


-- WHAT THE RULE ASKS OF THE PROGRAM

data Fx =
  Fx
    { fxCaps :: Map.Map CloneId [(String, Class)]
    , fxOwn :: OwnCtx
    , fxValues :: Set.Set CloneId            -- the clones that are values
    , fxTotal :: Set.Set CloneId             -- the functions without captured variables whose body is total
    , fxReaders :: Set.Set CloneId           -- those of them that ask for a length or look into a value
    }


-- | the clones in which reads were moved, with their new body (the caller keeps every other clone as it is). The clones have their
-- borrow inference (`mdOwn`); `root` (the `main` value) is left alone, as in the Rc pass
readOrder :: Maybe CloneId -> Map.Map CloneId [(String, Class)] -> OwnCtx -> [MDef] -> Map.Map CloneId MDef
readOrder root caps own clones =
  Map.fromList
    [ (mdClone d, d { mdBody = Just b' })
    | d <- clones, Just (mdClone d) /= root, Just b <- [mdBody d], reads_ fx b
    , let (b', n) = runState (order fx (ownedAtEntry d) [] b) 0, n > 0 ]
  where
    values = Set.fromList [ mdClone d | d <- clones, mdKind d == Value ]
    functions = [ (mdClone d, b) | d <- clones, mdKind d == Function, null (Map.findWithDefault [] (mdClone d) caps), Just b <- [mdBody d] ]
    -- two rounds: a total function may call total functions that call none
    fx0 = Fx caps own values Set.empty Set.empty
    fx1 = widen fx0
    fx = widen fx1
    widen f =
      let ts = [ (c, b) | (c, b) <- functions, total f [] b ]
      in f { fxTotal = Set.fromList (map fst ts), fxReaders = Set.fromList [ c | (c, b) <- ts, reads_ f b ] }
    ownedAtEntry d =
      Map.fromList ([ (n, Nothing) | ((n, _), o) <- zip (mdParams d) (paramOwns d), o == Owned ]
                    ++ (if mdCapsOwned d then [ (n, Nothing) | (n, _) <- Map.findWithDefault [] (mdClone d) caps ] else []))


-- | does the expression contain a read that is worth moving: a length, or a `case` on a variable (`Array.length` is one)?
reads_ :: Fx -> MExpr -> Bool
reads_ fx e =
  case mNode e of
    MKernel k _ -> isLength k
    MGlobal c -> Set.member c (fxReaders fx)
    MCase s _ | heldBy s -> True
    _ -> any (reads_ fx) (children e)


isLength :: String -> Bool
isLength k = k `elem` [vectorKernelId "length", "elm/core:Elm.JsArray.length", "elm/core:String.length"]


-- PLACES

-- A place is a variable or a field of one, as a string: `m` is "m", its field 2 is "m 2", field 0 of that "m 2 0" (no name of a
-- variable has a space). Two places overlap when one is the other or a part of it.
type Place = String


overlap :: Place -> Place -> Bool
overlap a b = a == b || List.isPrefixOf (a ++ " ") b || List.isPrefixOf (b ++ " ") a


placeOf :: MExpr -> Maybe Place
placeOf e =
  case mNode e of
    MLocal n -> Just n
    MAccess r _ i -> fmap (\p -> p ++ " " ++ show i) (placeOf r)
    _ -> Nothing


rootOf :: Place -> String
rootOf = takeWhile (/= ' ')


-- | the expression with each field of a variable as a variable of its own, named by its place
placed :: MExpr -> MExpr
placed e =
  case placeOf e of
    Just p -> e { mNode = MLocal p }
    Nothing -> e { mNode = mapNode placed (mNode e) }


-- | does the expression use the place, a part of it, or what it is a part of?
uses :: Fx -> Place -> MExpr -> Bool
uses fx p e = any (overlap p) (Map.keys (freeVars (fxCaps fx) (placed e)))


-- | the places that the expression consumes
consumed :: Fx -> MExpr -> [Place]
consumed fx e = Set.toList (ownedVars (fxOwn fx) (placed e))


-- | the places that an operand consumes, where it is: a variable that a function only borrows is not consumed. `whole` makes the
-- expression from its operands
consumedAt :: Fx -> ([MExpr] -> MExpr) -> [MExpr] -> MExpr -> [MExpr] -> [Place]
consumedAt fx whole before x rest = filter (\p -> uses fx p x) (consumed fx (whole (map blank before ++ x : map blank rest)))
  where
    blank y = y { mNode = MLit LUnit }


-- | a reference that the node uses as it is: read (or taken) when the call happens, after all operands
heldBy :: MExpr -> Bool
heldBy e = refClass (mRep e) && viewRoot e /= Nothing


-- THE WALK

-- the variables in scope that own a count, each with the variable that it is a part or another name of
type Env = Map.Map String (Maybe String)


-- | `later`: what is evaluated after the expression, or uses its variables then
order :: Fx -> Env -> [MExpr] -> MExpr -> State Int MExpr
order fx env later e
  | not (reads_ fx e) = return e
  | otherwise =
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
          let (n', binds, xs') = moveReads fx env (\ys -> e { mNode = build ys }) after n xs
          put n'
          ys <- inOrder after xs' xs'
          return (foldr (\(x, r) b -> MExpr (mRep e) (MLetVal x r b)) (e { mNode = build ys }) binds)
    -- each operand: after it come the other operands, and those that are used as they are
    inOrder _ _ [] = return []
    inOrder after held (x : rest) =
      do  x' <- order fx env (rest ++ filter heldBy held ++ after) x
          rest' <- inOrder after held rest
          return (x' : rest')


isLazy :: MExpr -> Bool
isLazy h =
  case mNode h of
    MKernel k _ -> k == "elm/core:Basics.and" || k == "elm/core:Basics.or"
    _ -> False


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
    dies others rest p =
      Map.member (rootOf p) env && not (any (uses fx p) after) && not (any (\o -> heldBy o && uses fx p o) others)
      && parentDies env rest (Map.findWithDefault Nothing (rootOf p) env)
    parentDies scope rest parent =
      case parent of
        Nothing -> True
        Just q -> Map.member q scope && not (any (uses fx q) (rest ++ after))
                  && parentDies (Map.delete q scope) rest (Map.findWithDefault Nothing q scope)


firstJust :: [Maybe a] -> Maybe a
firstJust ms =
  case ms of
    [] -> Nothing
    Just x : _ -> Just x
    Nothing : rest -> firstJust rest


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


-- TOTAL

-- what the tests around an expression say: the index is not negative; the index is below the length of the vector
data Fact
  = NotNegative String
  | Below String Place
  deriving (Eq)


-- | does the expression give a value whenever it is evaluated, and do nothing else?
total :: Fx -> [Fact] -> MExpr -> Bool
total fx facts e =
  case mNode e of
    MLit _ -> True
    MLocal _ -> True
    MGlobal c -> Set.member c (fxValues fx)
    MCtor _ _ _ -> True
    MCall h args -> callee h args && all (total fx facts) args
    MIf bs f -> all (\(c, b) -> total fx facts c && total fx (factsOf c ++ facts) b) bs && total fx facts f
    MLetVal x v b -> total fx facts v && total fx (without [x]) b
    MCase s bs -> total fx facts s && all (\(p, b) -> total fx (without (map fst (patBinders p))) b) bs
    MAccess r _ _ -> total fx facts r
    MRecord fs -> all (total fx facts . snd) fs
    MTuple xs -> all (total fx facts) xs
    _ -> False
  where
    callee h args =
      case mNode h of
        MCtor _ _ _ -> True
        MGlobal c -> Set.member c (fxTotal fx)
        MKernel k _
          | k == vectorKernelId "unsafeGet", [i, v] <- args, Just ix <- indexText i, Just p <- placeOf v ->
              (NotNegative ix `elem` facts || isNatural i) && Below ix p `elem` facts
          | otherwise -> totalKernel k args
        _ -> False
    -- a name that is bound again is another value
    without names = [ x | x <- facts, not (any (named x) names) ]
    named x n =
      case x of
        NotNegative i -> i == n
        Below i p -> i == n || rootOf p == n


factsOf :: MExpr -> [Fact]
factsOf c =
  case mNode c of
    MCall h [a, b] | MKernel k _ <- mNode h ->
      case k of
        "elm/core:Basics.and" -> factsOf a ++ factsOf b
        "elm/core:Basics.le" -> atLeast b a
        "elm/core:Basics.ge" -> atLeast a b
        "elm/core:Basics.lt" -> below a b
        "elm/core:Basics.gt" -> below b a
        _ -> []
    _ -> []
  where
    atLeast i low = [ NotNegative ix | isNatural low, Just ix <- [indexText i] ]
    below i len =
      case mNode len of
        MCall h [v] | MKernel k _ <- mNode h, k == vectorKernelId "length", Just ix <- indexText i, Just p <- placeOf v -> [Below ix p]
        _ -> []


-- an index that a test can speak of: a variable or a literal
indexText :: MExpr -> Maybe String
indexText i =
  case mNode i of
    MLocal n -> Just n
    MLit (LInt k) -> Just (show k)
    _ -> Nothing


isNatural :: MExpr -> Bool
isNatural i =
  case mNode i of
    MLit (LInt k) -> k >= 0
    _ -> False


-- | the kernels that a read may use: total, without effect, and nothing kept
totalKernel :: String -> [MExpr] -> Bool
totalKernel k args
  | isLength k = True
  | Just op <- List.stripPrefix "elm/core:Basics." k =
      op `elem` ["add", "sub", "mul", "fdiv", "idiv", "negate", "toFloat", "round", "floor", "ceiling", "truncate", "not", "and", "or", "xor"]
      || (op `elem` comparisons && scalars)
      || (op `elem` ["modBy", "remainderBy"] && any (\m -> isNatural m && indexText m /= Just "0") (take 1 args))      -- by a literal
  | Just op <- List.stripPrefix "elm/core:Bitwise." k = op `elem` bitwise
  | Just (_, op) <- Sized.parseKernelId k =
      op `elem` (["add", "sub", "mul", "neg", "fromInt", "toInt", "toFloat"] ++ bitwise) || (op `elem` comparisons && scalars)
  | otherwise = k `elem` ["elm/core:Char.toCode", "elm/core:Char.fromCode"]
  where
    comparisons = ["eq", "neq", "lt", "gt", "le", "ge", "compare"]
    bitwise = ["and", "or", "xor", "complement", "shiftLeftBy", "shiftRightBy", "shiftRightZfBy"]
    -- `==` and `compare` crash on functions, and may walk a large value: only at scalars
    scalars = all (\a -> mRep a `elem` [CI64, CF64, CU32, CEnum, CUnit]) args
