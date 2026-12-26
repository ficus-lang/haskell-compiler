{-# OPTIONS_GHC -Wall #-}
{-# LANGUAGE PatternGuards #-}
module Firmiana.Mono.StrideGuardCheck
  ( strideGuardCheck
  , strideErrors
  , strideFastDefs
  , strideFastProgram
  , strideCopies
  , strideMutate
  , Shape(..)
  , shapeOf
  , Form(..)
  , testOf
  , Copy(..)
  , Strip(..)
  , stripLoop
  , testsAnywhere
  , Helpers
  , helpersOf
  )
  where


-- PT-1 (docs/notes/PT-1.md): the independent checker of the claims of Firmiana.Mono.StrideGuard, and the fast loop F itself.
--
-- A claim (`StrideClaim`, `mpStrides`) is about a self tail loop with a counter x among its parameters. The C generator writes the loop
-- twice in one function: as it is, and as F, the same body without the bounds tests that the claim names. A call runs in F when the
-- condition of Firmiana.Mono.CGen.StrideGuard holds at its entry. Nothing in a claim is believed: `shapeOf` reads the shape of the loop
-- from the body, and the claim must be that shape; a test leaves F only when its own index and vector, computed here from the body
-- (`formOf`, `vecOf`), are those of a claimed test (`stripLoop`). So a wrong claim is an error, or F keeps the test.
--
-- What is proved, for a claim with counter x, end e, step s and tests ((a*x + c) >> k) < length v:
--
--   * EXIT: the first test of the body is `x >= e` (up) or `x < e` (down), and every self tail call stands behind it. In front of it
--     nothing is taken out of F.
--   * COUNTER: every self tail call passes x + s (up) or x - s (down): s a literal above 0, or going up a parameter.
--   * UNCHANGED: e, s and the parameters in c are literals or parameters that every self tail call passes on as they are.
--   * INDEX: computed as a linear form in the parameters, each step a ring operation, so the form equals the program's own wrapping sum
--     modulo 2^64, whatever overflows on the way. The C computes c with the same wrapping operations.
--   * LENGTH: v is a reference parameter, and every self tail call passes at its place a vector of the same length: v itself, or what
--     `set` and `swap` make of it, also in a helper function. `push`, `slice`, `append` and unknown calls give no such vector.
--
-- With the condition (its terms are listed in Firmiana.Mono.CGen.StrideGuard) every turn of F has 0 <= x < 2^56 (up) or <= 2^56 (down),
-- 1 <= a <= 64 and 0 <= c <= 2^61: a*x + c is below 2^63, and it is at most its value at the last (up) or first (down) x, whose index
-- is below the length. x + s cannot wrap, as s <= 2^62. Names mean what the scopes of the body say (`Env` follows them): no assumption
-- that they are different.
--
-- HELPERS: a test often stands in a function that the loop calls (markStride -> markBit -> Vector.update). F then calls a COPY of the
-- helper without the test. A copy is a clone of the program; its body must be exactly what `strip` makes of its origin at that call,
-- with the arguments of that call, and no other code may refer to a copy (`strideGuardCheck`). A helper is a function that is no loop,
-- is not called again by itself, and captures nothing.
--
-- The counts: F and the copies are checked by Firmiana.Mono.RcCheck and Firmiana.Mono.HoistCheck like any body (`strideFastProgram`).
--
-- VEC-LOOP (Firmiana.Mono.VecLoop, docs/notes/VEC-LOOP.md; FIRMIANA_NO_VECLOOP=1 turns it off), all read from the body as above:
--
--   * FLIPPED EXIT: `if x < e then T else X` with every self tail call in T and none in X is EXIT going up; F strips T only.
--   * FOLLOWER: an Int parameter f that every self tail call passes as f + s (the counter's step, up) may be the base of a test in place
--     of x (`siBase`). The claim lists it (`sgFollowers`) and the condition adds 0 <= f <= x: f and x grow alike, so f <= x < e.
--   * COUNTER BY 0 OR 1: an Int parameter g that every self tail call passes as g or g + d, every result of d the literal 0 or 1
--     (`creepersOf`), may be the index of a test as it is (scale 1, no offset, shift 0). The claim lists it (`sgCreepers`); the condition
--     has 0 <= g <= 2^56 and g + (e - x) <= length: there are at most e - x turns (s >= 1), each adds at most 1.
--
-- GG-1 (Firmiana.Mono.QueryBound, docs/notes/GG-1.md), all read from the body as above:
--
--   * STEADY STRUCT: a struct parameter that every self tail call passes on as it is (`shSteadyRefs`); its fields are the same in
--     every turn. With the steady Int parameters they are the atoms of a range (`rangeOf`, the rules in Firmiana.Mono.QueryBound).
--   * BOUND TEST (rule 4, FIRMIANA_NO_QUERYBOUND=1 off): a bounds test that no form proves, whose index has a range with lo >= 0 and
--     whose vector is a steady vector parameter or a vector field of a steady struct, goes when the claim names (sup, vector)
--     (`sgBounds`); the condition adds sup < length. A branch on `x < k` (and the like) narrows the range of x in its two sides.
--   * UNSIGNED DIVISION (rule 2, FIRMIANA_NO_UDIV=1 off): `x // c`, `remainderBy c x`, `modBy c x` (literal c > 0) with lo of x >= 0
--     become the Word64 kernels, in F and its copies alone.
--   The atoms that a bound or a division stands on are the claim's facts (`sgFacts`); the condition has 0 <= a <= 2^56 for each.


import Control.Monad (forM)
import Control.Monad.State.Strict (State, gets, modify', runState)
import qualified Data.List as List
import qualified Data.Map.Strict as Map
import qualified Data.Maybe as Maybe
import qualified Data.Set as Set

import Firmiana.Mono.Class
import Firmiana.Mono.Free (patVars)
import Firmiana.Mono.Ir
import Firmiana.Mono.Kernel (vectorKernelId)
import Firmiana.Mono.RangeGuardCheck (indexTest, intKernel, mapKids, untestedKernel, updateTests, vecKernel)
import Firmiana.Mono.Tail (selfCall, selfTailCalls)
import Firmiana.Mono.VecLoop (creepersOf, hasSelfCall, vecLoopEnabled)
import qualified Firmiana.Mono.QueryBound as QB
import Firmiana.Mono.Unroll (unrollEnabled)


-- FORMS


-- | ((the sum of the parameters, each times its factor) + const) >> shift, on the values that the parameters have at the head of a turn
data Form = Form { fmFactors :: Map.Map Int Integer, fmConst :: Integer, fmShift :: Integer }
  deriving (Eq, Show)


-- | what is known of the names in scope: the Int ones that have a form, and the vectors with the length of a parameter; GG-1: the Int
-- ones that have a range, the vectors that are a parameter or a field of one, and the names of struct parameters
data Env =
  Env
    { enForms :: Map.Map String Form
    , enVecs :: Map.Map String Int
    , enRanges :: Map.Map String QB.Range
    , enRefs :: Map.Map String BoundVec
    , enStructs :: Map.Map String Int
    }


noEnv :: Env
noEnv = Env Map.empty Map.empty Map.empty Map.empty Map.empty


-- GG-1: ranges are followed only when a rule uses them
boundsOn :: () -> Bool
boundsOn () = QB.queryBoundEnabled () || QB.udivEnabled ()


type Clones = Map.Map CloneId MDef


-- | the functions that may have a copy (`helpersOf`)
type Helpers = Map.Map CloneId MDef


literal :: Integer -> Form
literal n = Form Map.empty n 0


parameter :: Int -> Form
parameter i = Form (Map.singleton i 1) 0 0


-- numbers far inside Int, so that each can be written as a C literal
small :: Integer -> Bool
small n = abs n < 2 ^ (62 :: Int)


-- a form without the factors that are 0; Nothing: a number is too large
formed :: Map.Map Int Integer -> Integer -> Integer -> Maybe Form
formed factors c k
  | all small (Map.elems factors) && small c = Just (Form (Map.filter (/= 0) factors) c k)
  | otherwise = Nothing


constantOf :: Form -> Maybe Integer
constantOf f = if Map.null (fmFactors f) && fmShift f == 0 then Just (fmConst f) else Nothing


-- | the form of an Int expression. `path`: the helpers that this expression is in
formOf :: Helpers -> [CloneId] -> Env -> MExpr -> Maybe Form
formOf hs path env e =
  case mNode e of
    MLit (LInt n) | mRep e == CI64, small n -> Just (literal n)
    MLocal n -> Map.lookup n (enForms env)
    MLetVal n v b -> formOf hs path (bind hs path env n v) b
    MCall (MExpr _ (MGlobal c)) args
      | Just d <- helper hs path c args, Just b <- mdBody d -> formOf hs (c : path) (callEnv hs path env d args) b
    MCall (MExpr _ (MKernel "elm/core:Bitwise64.shiftRightBy" _)) [k, a]
      | Just n <- go k >>= constantOf, n >= 0, n <= 63, Just f <- go a, fmShift f == 0 -> Just f { fmShift = n }
    _ | Just [a, b] <- intKernel "add" e, Just f <- go a, Just g <- go b -> combine 1 f g
      | Just [a, b] <- intKernel "sub" e, Just f <- go a, Just g <- go b -> combine (-1) f g
      | Just [a] <- intKernel "negate" e, Just g <- go a -> combine (-1) (literal 0) g
      | Just [a, b] <- intKernel "mul" e, Just f <- go a, Just g <- go b ->
          case (constantOf f, constantOf g) of
            (Just n, _) -> times n g
            (_, Just n) -> times n f
            _ -> Nothing
    _ -> Nothing
  where
    go = formOf hs path env
    combine sign f g
      | fmShift f == 0 && fmShift g == 0 =
          formed (Map.unionWith (+) (fmFactors f) (Map.map (sign *) (fmFactors g))) (fmConst f + sign * fmConst g) 0
      | otherwise = Nothing
    times n f
      | fmShift f == 0 = formed (Map.map (n *) (fmFactors f)) (n * fmConst f) 0
      | otherwise = Nothing


-- | the parameter that has the length of this vector (at the head of the turn)
vecOf :: Helpers -> [CloneId] -> Env -> MExpr -> Maybe Int
vecOf hs path env e =
  case mNode e of
    MLocal n -> Map.lookup n (enVecs env)
    MLetVal n v b -> vecOf hs path (bind hs path env n v) b
    MSeq _ b -> go b
    MDup _ b -> go b
    MDrop _ b -> go b
    MOwn b -> go b
    MIf bs f -> same (map (go . snd) bs ++ [go f])
    MCase _ bs -> same [ vecOf hs path (forget (patVars p) env) b | (p, b) <- bs ]
    MCall (MExpr _ (MGlobal c)) args
      | Just d <- helper hs path c args, Just b <- mdBody d -> vecOf hs (c : path) (callEnv hs path env d args) b
    _ | Just (op, args) <- vecKernel e, op /= "length", v : _ <- reverse args -> go v
    _ -> Nothing
  where
    go = vecOf hs path env
    same rs = case rs of { Just r : _ | all (== Just r) rs -> Just r; _ -> Nothing }


bind :: Helpers -> [CloneId] -> Env -> String -> MExpr -> Env
bind hs path env n v =
  case mRep v of
    CI64 -> known { enForms = put (formOf hs path env v) (enForms known), enRanges = put (rangeOf hs path env v) (enRanges known) }
    CRef -> known { enVecs = put (vecOf hs path env v) (enVecs known), enRefs = put (refOf env v) (enRefs known) }
    CStruct _ -> known { enStructs = put (structOf env v) (enStructs known) }
    _ -> known
  where
    known = forget [n] env
    put r m = maybe m (\x -> Map.insert n x m) r


forget :: [String] -> Env -> Env
forget ns env =
  Env (foldr Map.delete (enForms env) ns) (foldr Map.delete (enVecs env) ns) (foldr Map.delete (enRanges env) ns)
      (foldr Map.delete (enRefs env) ns) (foldr Map.delete (enStructs env) ns)


-- | GG-1: the struct parameter that a name is
structOf :: Env -> MExpr -> Maybe Int
structOf env e = case mNode e of { MLocal n -> Map.lookup n (enStructs env); _ -> Nothing }


-- | GG-1: the vector parameter, or the vector field of a struct parameter, that an expression is
refOf :: Env -> MExpr -> Maybe BoundVec
refOf env e
  | not (boundsOn ()) = Nothing
  | otherwise =
      case mNode e of
        MLocal n -> Map.lookup n (enRefs env)
        MAccess x _ j | mRep e == CRef, CStruct fs <- mRep x, j < length fs, fs !! j == CRef, Just p <- structOf env x -> Just (BVecField p j)
        _ -> Nothing


-- | GG-1: the range of an Int expression (Firmiana.Mono.QueryBound). `path`: the helpers that this expression is in
rangeOf :: Helpers -> [CloneId] -> Env -> MExpr -> Maybe QB.Range
rangeOf hs path env e
  | not (boundsOn ()) = Nothing
  | otherwise =
      case mNode e of
        MLit (LInt n) | mRep e == CI64 -> QB.litRange n
        MLocal n -> Map.lookup n (enRanges env)
        MLetVal n v b -> rangeOf hs path (bind hs path env n v) b
        MOwn b -> go b
        MDup _ b -> go b
        MDrop _ b -> go b
        MAccess x _ j | mRep e == CI64, CStruct fs <- mRep x, j < length fs, fs !! j == CI64, Just p <- structOf env x -> Just (QB.atomRange (BoundField p j))
        -- (the analysis makes no copy: it follows helpers deeper than the walk, Gourdon's query has five in a row)
        MCall (MExpr _ (MGlobal c)) args
          | Just d <- Map.lookup c hs, length args == length (mdParams d), length path < maxRangeDepth, c `notElem` path, Just b <- mdBody d ->
              rangeOf hs (c : path) (callEnv hs path env d args) b
        _ -> QB.kernelRange go e
  where go = rangeOf hs path env


maxRangeDepth :: Int
maxRangeDepth = 8


-- the parameters of a helper, bound to the arguments of this call
callEnv :: Helpers -> [CloneId] -> Env -> MDef -> [MExpr] -> Env
callEnv hs path env d args
  | hoisted d = env      -- GG-1: a hoisted value reads its captures by name, in the scope of the call
  | otherwise =
  Env (Map.fromList [ (n, f) | ((n, CI64), a) <- given, mRep a == CI64, Just f <- [formOf hs path env a] ])
      (Map.fromList [ (n, r) | ((n, CRef), a) <- given, mRep a == CRef, Just r <- [vecOf hs path env a] ])
      (Map.fromList [ (n, r) | ((n, CI64), a) <- given, mRep a == CI64, Just r <- [rangeOf hs path env a] ])
      (Map.fromList [ (n, r) | ((n, CRef), a) <- given, mRep a == CRef, Just r <- [refOf env a] ])
      (Map.fromList [ (n, p) | ((n, CStruct _), a) <- given, Just p <- [structOf env a] ])
  where given = zip (mdParams d) args


-- | the function of this call, when it is a helper that may have a copy
helper :: Helpers -> [CloneId] -> CloneId -> [MExpr] -> Maybe MDef
helper hs path c args =
  case Map.lookup c hs of
    Just d | length args == length (mdParams d), length path < maxDepth, c `notElem` path -> Just d
    _ -> Nothing


-- | the helpers of a program: functions that are no loop, capture nothing, own no captured variable, and are small (they are followed at
-- every call, `maxDepth` deep)
helpersOf :: MProgram -> Map.Map CloneId [(String, Class)] -> Helpers
helpersOf program caps =
  Map.fromList
    [ (mdClone d, d)
    | d <- mpClones program, mdKind d == Function, Just (mdClone d) /= mpMain program, not (mdCapsOwned d), Just b <- [mdBody d]
    , null (Map.findWithDefault [] (mdClone d) caps) || (hoisted d && unrollEnabled ()), atMost maxHelper b >= 0, null (selfTailCalls d), distinctParams d ]


-- | GG-1 rule 3 (FIRMIANA_NO_UNROLL=1 off): a local value of a polymorphic type (`step = if .. then 1 else 0`: a `number`), which the
-- specializer makes a clone without parameters that captures what it reads (Gourdon's compaction). Its captures have the names of
-- the scope it is called in, so the walk follows it with the names of the call.
hoisted :: MDef -> Bool
hoisted d = Maybe.isJust (mdLifted d) && null (mdParams d)


distinctParams :: MDef -> Bool
distinctParams d = let ns = map fst (mdParams d) in List.nub ns == ns


-- how deep helpers are followed, and the greatest size of one
maxDepth, maxHelper :: Int
maxDepth = 4
maxHelper = 60


-- n less the nodes of the expression; below 0: it has more (the count stops there)
atMost :: Int -> MExpr -> Int
atMost n e = List.foldl' (\k x -> if k < 0 then k else atMost k x) (n - 1) (children e)


-- THE SHAPE OF THE LOOP


-- | what the body alone says about the loop
data Shape =
  Shape
    { shCounter :: Int
    , shUp :: Bool
    , shEnd :: StrideTerm
    , shStep :: StrideTerm
    , shSteady :: Set.Set Int               -- the Int parameters that every turn passes on as they are
    , shVecs :: Set.Set Int                 -- the reference parameters whose place has a vector of the same length in every turn
    , shFlipped :: Bool                     -- VEC-LOOP R1: the exit test is `x < e`, the turns behind its then branch
    , shFollowers :: Set.Set Int            -- VEC-LOOP R2: the Int parameters passed on as f + s (up)
    , shCreepers :: Set.Set Int             -- VEC-LOOP R3: the Int parameters passed on plus 0 or 1 (up)
    , shSteadyRefs :: Set.Set Int           -- GG-1: the struct parameters that every turn passes on as they are
    }
  deriving (Eq, Show)


-- the parameters at the head of a turn
headEnv :: MDef -> Env
headEnv d =
  Env (Map.fromList [ (n, parameter i) | (i, (n, CI64)) <- params ]) (Map.fromList [ (n, i) | (i, (n, CRef)) <- params ])
      (if boundsOn () then Map.fromList [ (n, QB.atomRange (BoundParam i)) | (i, (n, CI64)) <- params ] else Map.empty)
      (if boundsOn () then Map.fromList [ (n, BVecParam i) | (i, (n, CRef)) <- params ] else Map.empty)
      (Map.fromList [ (n, i) | (i, (n, CStruct _)) <- params ])
  where params = zip [0 ..] (mdParams d)


-- | the shape, or the reason why the loop has none ("exit", "end", "step"). `fns`: the functions of the program (VEC-LOOP R3)
shapeOf :: Helpers -> Map.Map CloneId MDef -> MDef -> Either String Shape
shapeOf hs fns d =
  case mdBody d >>= exitOf hs d (headEnv d) of
    Nothing -> Left "exit"
    Just (x, up, end, live, flipped) ->
      let turns = concat [ jumps env b | (env, b) <- live ]
          jumps = turnsOf hs d
          forms i = [ formOf hs [] env (args !! i) | (env, args) <- turns ]
          ints = [ i | (i, (_, CI64)) <- params ]
          steady = Set.fromList [ i | i <- ints, all (== Just (parameter i)) (forms i) ]
          vecs = Set.fromList [ i | (i, (_, CRef)) <- params, and [ vecOf hs [] env (args !! i) == Just i | (env, args) <- turns ] ]
          structs = Set.fromList [ i | (i, (_, CStruct _)) <- params, and [ structOf env (args !! i) == Just i | (env, args) <- turns ] ]
          fixed t = case t of { StrideLit _ -> True; StrideParam i -> Set.member i steady }
      in
      if null turns || length turns /= length (selfTailCalls d) then Left "exit"       -- a jump that is not behind the exit test
      else if not (distinctParams d && fixed end) then Left "end"
      else
        case List.nub (forms x) of
          [Just f] | Just s <- stepOf x up f, fixed s ->
            let follows i = all (== Just (plusStep i s)) (forms i)
                followers = if up && vecLoopEnabled () then Set.fromList [ i | i <- ints, i /= x, not (Set.member i steady), follows i ] else Set.empty
                creepers = if up then Set.difference (creepersOf fns d x) (Set.union steady followers) else Set.empty
            in Right (Shape x up end s steady vecs flipped followers creepers structs)
          _ -> Left "step"
  where
    params = zip [0 ..] (mdParams d)
    -- f + s, as a form
    plusStep i s =
      case s of
        StrideLit n -> Form (Map.singleton i 1) n 0
        StrideParam p -> Form (Map.fromList [(i, 1), (p, 1)]) 0 0
    stepOf x up f
      | fmShift f /= 0 || Map.lookup x (fmFactors f) /= Just 1 = Nothing
      | otherwise =
          case (Map.toList (Map.delete x (fmFactors f)), fmConst f) of
            ([], n) | up, n > 0 -> Just (StrideLit n)
                    | not up, n < 0 -> Just (StrideLit (negate n))
            ([(p, 1)], 0) | up -> Just (StrideParam p)
            _ -> Nothing


-- | the exit test at the head of a body: the counter, up or down, the end, what stands behind the test, with its names, and whether
-- the exit is flipped (VEC-LOOP R1)
exitOf :: Helpers -> MDef -> Env -> MExpr -> Maybe (Int, Bool, StrideTerm, [(Env, MExpr)], Bool)
exitOf hs d env e =
  case mNode e of
    MLetVal n v b -> exitOf hs d (bind hs [] env n v) b
    MSeq _ b -> exitOf hs d env b
    MDup _ b -> exitOf hs d env b
    MDrop _ b -> exitOf hs d env b
    MIf [(c, t)] f | Just (x, end) <- flippedTest hs d env c t f -> Just (x, True, end, [(env, t)], True)
    MIf ((c, _) : bs) f | Just (x, up, end) <- exitTest hs env c -> Just (x, up, end, (env, f) : map (\(_, b) -> (env, b)) bs, False)
    _ -> Nothing


-- VEC-LOOP R1: `x < end` (or `end > x`) with the turns behind it and none in the else branch
flippedTest :: Helpers -> MDef -> Env -> MExpr -> MExpr -> MExpr -> Maybe (Int, StrideTerm)
flippedTest hs d env c t f
  | not (vecLoopEnabled ()) || not (hasSelfCall d t) || hasSelfCall d f = Nothing
  | otherwise =
      case exitTest hs env c of
        Just (x, False, end) | Just _ <- intKernel "lt" c -> Just (x, end)
                             | Just _ <- intKernel "gt" c -> Just (x, end)
        _ -> Nothing


-- `x >= end` or `x < end`, also written `end <= x` and `end > x`
exitTest :: Helpers -> Env -> MExpr -> Maybe (Int, Bool, StrideTerm)
exitTest hs env c
  | Just [x, e] <- intKernel "ge" c = test True x e
  | Just [e, x] <- intKernel "le" c = test True x e
  | Just [x, e] <- intKernel "lt" c = test False x e
  | Just [e, x] <- intKernel "gt" c = test False x e
  | otherwise = Nothing
  where
    test up x e =
      case (form x >>= term, form e >>= term) of
        (Just (StrideParam i), Just t) | t /= StrideParam i -> Just (i, up, t)
        _ -> Nothing
    form = formOf hs [] env
    term f =
      case (Map.toList (fmFactors f), fmConst f, fmShift f) of
        ([], n, 0) -> Just (StrideLit n)
        ([(i, 1)], 0, 0) -> Just (StrideParam i)
        _ -> Nothing


-- | the self tail calls of an expression in tail position, with the names in scope (the positions of Firmiana.Mono.Tail: `shapeOf` compares
-- the number with its list)
turnsOf :: Helpers -> MDef -> Env -> MExpr -> [(Env, [MExpr])]
turnsOf hs d env e =
  case mNode e of
    _ | Just args <- selfCall d e -> [(env, args)]
    MIf bs f -> concatMap (go env) (map snd bs ++ [f])
    MCase _ bs -> concat [ go (forget (patVars p) env) b | (p, b) <- bs ]
    MLetVal n v b -> go (bind hs [] env n v) b
    MSeq _ b -> go env b
    MDup _ b -> go env b
    MDrop _ b -> go env b
    MFreeTok _ b -> go env b
    MUnpack _ _ bs b -> go (forget [ n | (n, _, _) <- bs ] env) b
    MSpec _ _ bs t b -> go (forget (Maybe.maybeToList t ++ [ n | (n, _, _) <- bs ]) env) b
    _ -> []
  where go = turnsOf hs d


-- | the test of an index with this form against this vector, as a claim can name it; else the reason ("index", "vector", "offset")
testOf :: Shape -> Maybe Form -> Maybe Int -> Either String StrideTest
testOf sh form vec =
  case form of
    -- VEC-LOOP R3: a counter by 0 or 1, as it is
    Just f | [(g, 1)] <- Map.toList (fmFactors f), Set.member g (shCreepers sh), fmConst f == 0, fmShift f == 0 ->
      case vec of
        Just r | Set.member r (shVecs sh) -> Right (StrideTest 1 [] 0 0 r g)
        _ -> Left "vector"
    -- the counter, or (VEC-LOOP R2) a follower in its place
    Just f | b : _ <- [ i | i <- shCounter sh : Set.toList (shFollowers sh), Map.member i (fmFactors f) ]
           , Just a <- Map.lookup b (fmFactors f), a >= 1, a <= 64, fmShift f >= 0, fmShift f <= 63 ->
      let offs = Map.delete b (fmFactors f) in
      case vec of
        _ | not (all (`Set.member` shSteady sh) (Map.keys offs)) -> Left "index"
        Just r | Set.member r (shVecs sh) ->
          if Map.null offs && (fmConst f < 0 || fmConst f > 2 ^ (61 :: Int)) then Left "offset"       -- the condition would never hold
          else Right (StrideTest a (Map.toList offs) (fmConst f) (fmShift f) r b)
        _ -> Left "vector"
    _ -> Left "index"


-- THE FAST LOOP


-- | a copy of a helper: its clone, its origin, and its body as text (for the comparison)
data Copy = Copy { cpClone :: CloneId, cpOrigin :: CloneId, cpText :: String, cpBody :: MExpr }


-- | what the walk collects
data Strip =
  Strip
    { srSeen :: [([Maybe Form], Maybe Int)]    -- the bounds tests met: the indices of one test, and the vector
    , srGone :: [StrideTest]                   -- the tests taken out
    , srCopies :: [Copy]                       -- the copies that exist
    , srUsed :: [(CloneId, CloneId)]           -- the copies called: (the copy, its origin)
    , srNext :: Maybe Int                      -- the number of the next new copy; Nothing: none may be made
    , srErrors :: [String]
    , srSeenB :: [BoundTest]                   -- GG-1: the bound tests that could go (those that no form proves)
    , srGoneB :: [BoundTest]                   -- GG-1: the bound tests taken out
    , srNeeds :: Set.Set BoundAtom             -- GG-1: the atoms that what was taken out or made unsigned stands on
    , srRewrites :: Int                        -- GG-1: the divisions made unsigned
    }


-- an empty walk
walk :: [Copy] -> Maybe Int -> Strip
walk copies next = Strip [] [] copies [] next [] [] [] Set.empty 0


-- how much a walk has changed (a helper whose walk changed nothing keeps its name)
progress :: Strip -> Int
progress sr = length (srGone sr) + length (srGoneB sr) + srRewrites sr


type W a = State Strip a


-- | F: the body without the claimed tests. Everything up to the exit test, and the exit itself, stays as it is
stripLoop :: Helpers -> MDef -> Shape -> Bool -> [StrideTest] -> [BoundTest] -> [Copy] -> Maybe Int -> (MExpr, Strip)
stripLoop hs d sh ranges tests bounds copies next =
  runState (top (headEnv d) (Maybe.fromMaybe (MExpr CUnit (MLit LUnit)) (mdBody d))) (walk copies next)
  where
    cx = Cx hs sh tests bounds (ranges && boundsOn ())
    top env e =
      case mNode e of
        MLetVal n v b -> do { b' <- top (bind hs [] env n v) b; return e { mNode = MLetVal n v b' } }
        MSeq a b -> do { b' <- top env b; return e { mNode = MSeq a b' } }
        MDup vs b -> do { b' <- top env b; return e { mNode = MDup vs b' } }
        MDrop vs b -> do { b' <- top env b; return e { mNode = MDrop vs b' } }
        -- VEC-LOOP R1: the turns are behind the then branch, the else branch is the exit
        MIf [(c, a)] f | shFlipped sh, Just _ <- flippedTest hs d env c a f ->
          do  a' <- strip cx [] env a
              return e { mNode = MIf [(c, a')] f }
        MIf ((c, a) : bs) f | not (shFlipped sh), Just _ <- exitTest hs env c ->
          do  rest <- strip cx [] env (e { mNode = MIf bs f })
              return (case mNode rest of
                        MIf bs' f' | not (null bs) -> e { mNode = MIf ((c, a) : bs') f' }
                        _ -> e { mNode = MIf [(c, a)] rest })
        _ -> return e


-- | the bounds tests anywhere in a body and its helpers, whatever stands before them: is there anything to gain?
testsAnywhere :: Helpers -> MDef -> Bool
testsAnywhere hs d =
  case mdBody d of
    Nothing -> False
    Just b -> not (null (srSeen (snd (runState (strip (Cx hs noShape [] [] False) [] noEnv b) (walk [] Nothing)))))
  where noShape = Shape 0 True (StrideLit 0) (StrideLit 1) Set.empty Set.empty False Set.empty Set.empty Set.empty


data Cx = Cx { cxHelpers :: Helpers, cxShape :: Shape, cxTests :: [StrideTest], cxBounds :: [BoundTest], cxRanges :: Bool }


-- an expression behind the exit test (or a part of a helper called there), without the claimed tests
strip :: Cx -> [CloneId] -> Env -> MExpr -> W MExpr
strip cx path env e =
  case mNode e of
    MIf [] f -> go env f
    MIf ((c, a) : bs) f ->
      do  gone <- maybe (return False) (\(i, v) -> proved [i] v) (indexTest c)
          if gone then go env a
            else
              do  c' <- go env c
                  a' <- go (narrow True c) a
                  rest <- go (narrow False c) (e { mNode = MIf bs f })
                  return (case mNode rest of
                            MIf bs' f' | not (null bs) -> e { mNode = MIf ((c', a') : bs') f' }
                            _ -> e { mNode = MIf [(c', a')] rest })
    MCall h@(MExpr r (MKernel k key)) args ->
      do  gone <- maybe (return False) (\(is, v) -> proved is v) (updateTests e)
          args' <- mapM (go env) args
          -- GG-1 rule 2: an unsigned division of a value >= 0
          let unsigned = if QB.udivEnabled () && cxRanges cx && not gone then QB.unsignedKernel (rangeOf hs path env) e else Nothing
          case unsigned of
            Just (k', needs) | steadyAtoms needs ->
              do  modify' (\s -> s { srRewrites = srRewrites s + 1, srNeeds = Set.union needs (srNeeds s) })
                  return (e { mNode = MCall (MExpr r (MKernel k' (Key []))) args' })
            _ -> return (e { mNode = MCall (if gone then MExpr r (MKernel (untestedKernel k) key) else h) args' })
    MCall h@(MExpr r (MGlobal c)) args ->
      do  args' <- mapM (go env) args
          target <- case helper hs path c args of
                      Just d | Just b <- mdBody d ->
                        do  before <- gets progress
                            b' <- strip cx (c : path) (callEnv hs path env d args) b
                            after <- gets progress
                            if after == before then return c else copyOf c b'
                      _ -> return c
          return (e { mNode = MCall (if target == c then h else MExpr r (MGlobal target)) args' })
    MCall h args -> do { h' <- go env h; args' <- mapM (go env) args; return (e { mNode = MCall h' args' }) }
    MLam _ _ -> return e
    MLetVal n v b -> do { v' <- go env v; b' <- go (bind hs path env n v) b; return (e { mNode = MLetVal n v' b' }) }
    MSeq a b -> do { a' <- go env a; b' <- go env b; return (e { mNode = MSeq a' b' }) }
    MCase s bs ->
      do  s' <- go env s
          bs' <- forM bs (\(p, b) -> do { b' <- go (forget (patVars p) env) b; return (p, b') })
          return (e { mNode = MCase s' bs' })
    MAccess x n i -> do { x' <- go env x; return (e { mNode = MAccess x' n i }) }
    MUpdate x fs -> do { x' <- go env x; fs' <- fields fs; return (e { mNode = MUpdate x' fs' }) }
    MRecord fs -> do { fs' <- fields fs; return (e { mNode = MRecord fs' }) }
    MTuple xs -> do { xs' <- mapM (go env) xs; return (e { mNode = MTuple xs' }) }
    MList xs -> do { xs' <- mapM (go env) xs; return (e { mNode = MList xs' }) }
    MDup vs b -> do { b' <- go env b; return (e { mNode = MDup vs b' }) }
    MDrop vs b -> do { b' <- go env b; return (e { mNode = MDrop vs b' }) }
    MUnpack s c bs b -> do { b' <- go (forget [ n | (n, _, _) <- bs ] env) b; return (e { mNode = MUnpack s c bs b' }) }
    MSpec s cs bs t b ->
      do  b' <- go (forget (Maybe.maybeToList t ++ [ n | (n, _, _) <- bs ]) env) b
          return (e { mNode = MSpec s cs bs t b' })
    MReuse t kept b -> do { b' <- go env b; return (e { mNode = MReuse t kept b' }) }
    MFreeTok t b -> do { b' <- go env b; return (e { mNode = MFreeTok t b' }) }
    MOwn b -> do { b' <- go env b; return (e { mNode = MOwn b' }) }
    MLit _ -> return e
    MLocal _ -> return e
    MGlobal _ -> return e
    MKernel _ _ -> return e
    MCtor _ _ _ -> return e
  where
    hs = cxHelpers cx
    go = strip cx path
    fields fs = forM fs (\(n, v) -> do { v' <- go env v; return (n, v') })

    sh = cxShape cx

    -- GG-1: the names that the branches of a condition know more of
    narrow held c
      | not (QB.queryBoundEnabled ()) || not (cxRanges cx) = env
      | otherwise = env { enRanges = foldr (uncurry Map.insert) (enRanges env) (QB.narrowed (\n -> Map.lookup n (enRanges env)) held c) }

    -- GG-1: atoms that are the same in every turn (by the shape of the loop)
    steadyAtoms = all steadyAtom . Set.toList
    steadyAtom a = case a of { BoundParam i -> Set.member i (shSteady sh); BoundField p _ -> Set.member p (shSteadyRefs sh) }
    steadyVec v = case v of { BVecParam i -> Set.member i (shVecs sh); BVecField p _ -> Set.member p (shSteadyRefs sh) }

    -- are all the indices of this test in range by the claim?
    proved :: [MExpr] -> MExpr -> W Bool
    proved is v =
      do  let forms = map (formOf hs path env) is
              vec = vecOf hs path env v
              known = [ testOf (cxShape cx) f vec | f <- forms ]
              ts = [ t | Right t <- known, t `elem` cxTests cx ]
              ok = length ts == length is
              byForms = and [ case k of { Right _ -> True; Left _ -> False } | k <- known ]
          modify' (\s -> s { srSeen = (forms, vec) : srSeen s, srGone = if ok then ts ++ srGone s else srGone s })
          -- GG-1 rule 4: a test that no form proves, by the range of its indices
          case (if byForms || not (QB.queryBoundEnabled ()) || not (cxRanges cx) then Nothing else boundsOf is v) of
            Just (bts, needs) ->
              do  let claimed = all (`elem` cxBounds cx) bts
                  modify' (\s -> s { srSeenB = bts ++ srSeenB s
                                    , srGoneB = if claimed then bts ++ srGoneB s else srGoneB s
                                    , srNeeds = if claimed then Set.union needs (srNeeds s) else srNeeds s })
                  return claimed
            Nothing -> return ok

    boundsOf is v =
      do  vr <- refOf env v
          rs <- mapM (rangeOf hs path env) is
          let needs = Set.unions (map QB.rNeeds rs)
          if steadyVec vr && all ((>= 0) . QB.rLo) rs && not (any QB.rLoose rs) && steadyAtoms needs
            then Just ([ BoundTest (QB.rSup r) vr | r <- rs ], needs)
            else Nothing


-- the copy of this helper with this body: one that exists, or a new one (only while the claims are made)
copyOf :: CloneId -> MExpr -> W CloneId
copyOf c body =
  do  let text = show body
      copies <- gets srCopies
      next <- gets srNext
      case ([ cpClone x | x <- copies, cpOrigin x == c, cpText x == text ], next) of
        (n : _, _) -> used n
        ([], Just n) ->
          do  modify' (\s -> s { srCopies = srCopies s ++ [Copy (CloneId n) c text body], srNext = Just (n + 1) })
              used (CloneId n)
        ([], Nothing) ->
          do  modify' (\s -> s { srErrors = ("no copy of the helper c" ++ number c ++ " has the body that this call needs") : srErrors s })
              return c
  where
    used :: CloneId -> W CloneId
    used n = do { modify' (\s -> s { srUsed = if (n, c) `elem` srUsed s then srUsed s else srUsed s ++ [(n, c)] }); return n }


number :: CloneId -> String
number (CloneId n) = show n


-- the copies that a claim names, as they are in the program
claimedCopies :: Clones -> StrideClaim -> [Copy]
claimedCopies byId u =
  [ Copy c o (show b) b | (c, o) <- sgCopies u, Just d <- [Map.lookup c byId], Just b <- [mdBody d] ]


-- | the loop with F as its body (the claim has been checked). `byId`: the clones, with the copies
strideFastDef :: Helpers -> Clones -> MDef -> StrideClaim -> MDef
strideFastDef hs byId d u =
  case shapeOf hs byId d of
    Right sh -> d { mdBody = Just (fst (stripLoop hs d sh (sgRanges u) (sgTests u) (sgBounds u) (claimedCopies byId u) Nothing)) }
    Left _ -> d


-- | F for each claimed loop
strideFastDefs :: MProgram -> Map.Map CloneId [(String, Class)] -> Map.Map CloneId MDef
strideFastDefs program caps
  | Map.null (mpStrides program) = Map.empty
  | otherwise = Map.fromList [ (c, strideFastDef hs byId d u) | (c, u) <- Map.toList (mpStrides program), Just d <- [Map.lookup c byId] ]
  where
    byId = Map.fromList [ (mdClone d, d) | d <- mpClones program ]
    hs = helpersOf program caps


-- | the program with F in the place of each claimed loop (for RcCheck: F must be balanced and keep the claims of Firmiana.Mono.Hoist)
strideFastProgram :: MProgram -> Map.Map CloneId [(String, Class)] -> MProgram
strideFastProgram program caps =
  program { mpClones = [ Map.findWithDefault d (mdClone d) fast | d <- mpClones program ], mpStrides = Map.empty }
  where fast = strideFastDefs program caps


-- | the copies of helpers that the claims name
strideCopies :: MProgram -> Set.Set CloneId
strideCopies program = Set.fromList [ c | u <- Map.elems (mpStrides program), (c, _) <- sgCopies u ]


-- THE CHECK


-- | the violations of the claims (empty: every claim is proved)
strideGuardCheck :: MProgram -> Map.Map CloneId [(String, Class)] -> [String]
strideGuardCheck program caps =
  map ("stride guard check: " ++) (loops ++ take 5 strangers)
  where
    clones = mpClones program
    byId = Map.fromList [ (mdClone d, d) | d <- clones ]
    hs = helpersOf program caps
    copies = strideCopies program
    loops =
      [ maybe "?" mdName d ++ " (c" ++ number c ++ "): " ++ err
      | (c, u) <- Map.toList (mpStrides program)
      , let d = Map.lookup c byId
      , err <- take 1 (maybe ["no such clone"] (\x -> [ "it has a range guard too" | Map.member c (mpGuards program) ] ++ strideErrors hs byId x u) d) ]
    -- a copy is entered from F alone (and from the copies that F calls): F is not in the program, so any other mention is wrong
    strangers =
      [ mdName d ++ " (c" ++ number (mdClone d) ++ ") refers to c" ++ number c ++ ", a helper without its bounds tests"
      | d <- clones, not (Set.member (mdClone d) copies)
      , c <- maybe [] exprRefs (mdBody d) ++ Maybe.maybeToList (mdTwin d) ++ mdNeeds d
             ++ Maybe.maybeToList (Map.lookup (mdClone d) (mpUnique program) >>= ucDispatch)
      , Set.member c copies ]
      ++ [ "a member of a container's type is a helper without its bounds tests" | any (`Set.member` copies) (Map.elems (mpMembers program)) ]
      ++ [ "a loop is a helper without its bounds tests" | any (`Set.member` copies) (Map.keys (mpStrides program) ++ Maybe.maybeToList (mpMain program)) ]


-- | what is wrong with one claim
strideErrors :: Helpers -> Clones -> MDef -> StrideClaim -> [String]
strideErrors hs byId d u =
  case shapeOf hs byId d of
    Left why -> [ "the loop has no such shape: " ++ why ]
    Right sh ->
      let (_, sr) = stripLoop hs d sh (sgRanges u) (sgTests u) (sgBounds u) (claimedCopies byId u) Nothing in
      [ m | (m, True) <-
          [ ("a claim on a value", mdKind d /= Function)
          , ("the counter is not parameter " ++ show (sgCounter u), sgCounter u /= shCounter sh)
          , ("the loop goes the other way", sgUp u /= shUp sh)
          , ("the end is not " ++ show (sgEnd u), sgEnd u /= shEnd sh)
          , ("the step is not " ++ show (sgStep u), sgStep u /= shStep sh)
          , ("the step is not above 0, or too large", case shStep sh of { StrideLit n -> n < 1 || n > 2 ^ (62 :: Int); StrideParam _ -> False })
          , ("no test", null (sgTests u) && null (sgBounds u))
          , ("a test is claimed twice", List.nub (sgTests u) /= sgTests u)
            -- GG-1: the bound tests, and the facts are those that what F leaves out stands on
          , ("a bound test is claimed twice", List.nub (sgBounds u) /= sgBounds u)
          , ("bound tests or facts without the ranges", not (sgRanges u) && not (null (sgBounds u) && null (sgFacts u)))
          , ("the facts are not " ++ show (sgFacts u), sgFacts u /= Set.toAscList (srNeeds sr))
            -- VEC-LOOP: the followers and counters by 0 or 1 of the claim are those of the body that its tests stand on
          , ("the followers are not " ++ show (sgFollowers u), sgFollowers u /= bases (shFollowers sh))
          , ("the counters by 0 or 1 are not " ++ show (sgCreepers u), sgCreepers u /= bases (shCreepers sh))
          , ("a test stands on no counter", any (\t -> siBase t /= shCounter sh && notElem (siBase t) (sgFollowers u ++ sgCreepers u)) (sgTests u)) ] ]
      -- each claimed test is one that the body makes behind the exit test, with this index and this vector
      ++ [ "no bounds test of the loop is " ++ show t | t <- sgTests u, t `notElem` srGone sr ]
      ++ [ "no bounds test of the loop is " ++ show t | t <- sgBounds u, t `notElem` srGoneB sr ]
      ++ srErrors sr
      ++ [ "the copies called are not the copies claimed" | List.sort (srUsed sr) /= List.sort (sgCopies u) ]
      ++ concat [ copyErrors c o | (c, o) <- sgCopies u ]
  where
    bases set = List.nub [ siBase t | t <- sgTests u, Set.member (siBase t) set ]
    -- the body was compared by stripLoop; here the rest of the clone
    copyErrors c o =
      case (Map.lookup c byId, Map.lookup o hs) of
        (Just x, Just origin)
          | show x { mdBody = Nothing } == show origin { mdClone = c, mdBody = Nothing, mdTwin = Nothing } -> []
        _ -> [ "c" ++ number c ++ " is not a copy of the helper c" ++ number o ]


-- (a function with a signature: the T5 subset has no `==` on a record update whose type is open)
ofVector :: Int -> StrideTest -> StrideTest
ofVector r t = t { siVec = r }


onBase :: Int -> StrideTest -> StrideTest
onBase i t = t { siBase = i }


lessSup :: BoundTest -> BoundTest
lessSup t = t { btSup = SymSub (btSup t) (SymLit 1) }


onVec :: BoundVec -> BoundTest -> BoundTest
onVec v t = t { btVec = v }


-- FAULT INJECTION (FIRMIANA_RC_MUTATE=tN, the tests of the checker): the n-th fault, counting through the claims in order; each must be
-- rejected. The claim is wrong (counter, direction, end, step, each part of a test, the copies), or the body, a copy or another function
-- is changed under a claim that was right.
strideMutate :: Int -> MProgram -> Maybe MProgram
strideMutate n program =
  case drop n faults of
    f : _ -> Just f
    [] -> Nothing
  where
    byId = Map.fromList [ (mdClone d, d) | d <- mpClones program ]
    faults = concat [ map (claimed c) (wrongClaims d u) ++ map (changed c) (wrongBodies d u) ++ wrongCopies c u
                    | (c, u) <- Map.toList (mpStrides program), Just d <- [Map.lookup c byId] ]
    claimed c u = program { mpStrides = Map.insert c u (mpStrides program) }
    changed c d = program { mpClones = [ if mdClone x == c then d else x | x <- mpClones program ] }

    wrongClaims d u =
      let ints = [ i | (i, (_, CI64)) <- zip [0 ..] (mdParams d) ]
          refs = [ i | (i, (_, CRef)) <- zip [0 ..] (mdParams d) ]
          other t = case t of { StrideLit k -> StrideLit (k + 1); StrideParam _ -> StrideLit 1 } in
      [ u { sgUp = not (sgUp u) }, u { sgStep = other (sgStep u) }, u { sgEnd = other (sgEnd u) } ]
      ++ [ u { sgTests = [] } | not (null (sgTests u)) ]       -- (GG-1: a claim with bound tests alone has none)
      ++ [ u { sgCounter = i } | i <- take 1 [ i | i <- ints, i /= sgCounter u ] ]
      ++ [ u { sgTests = [ if j == k then t' else x | (k, x) <- zip [0 :: Int ..] (sgTests u) ] }
         | (j, t) <- zip [0 ..] (sgTests u)
         , t' <- [ t { siScale = siScale t + 1 }, t { siConst = siConst t + 1 }, t { siShift = (siShift t + 1) `mod` 64 } ]
                 ++ [ t { siOffsets = drop 1 (siOffsets t) } | not (null (siOffsets t)) ]
                 ++ [ t { siOffsets = [ (i, 1) ] } | null (siOffsets t), i <- take 1 [ i | i <- ints, i /= sgCounter u ] ]
                 ++ [ x | x <- take 1 [ x | r <- refs, r /= siVec t, let { x = ofVector r t }, x `notElem` sgTests u ] ] ]
      ++ [ u { sgCopies = drop 1 (sgCopies u) } | not (null (sgCopies u)) ]
      -- VEC-LOOP: a follower or a counter by 0 or 1 left out, a test on another parameter
      ++ [ u { sgFollowers = drop 1 (sgFollowers u) } | not (null (sgFollowers u)) ]
      ++ [ u { sgCreepers = drop 1 (sgCreepers u) } | not (null (sgCreepers u)) ]
      ++ [ u { sgTests = [ if j == k then onBase i t else x | (k, x) <- zip [0 :: Int ..] (sgTests u) ] }
         | (j, t) <- take 1 (zip [0 ..] (sgTests u)), i <- take 1 [ i | i <- ints, i /= siBase t ] ]
      -- GG-1: a fact left out, a bound one less, a bound test of another vector
      ++ [ u { sgFacts = drop 1 (sgFacts u) } | not (null (sgFacts u)) ]
      ++ [ u { sgRanges = False } | sgRanges u, not (null (sgBounds u) && null (sgFacts u)) ]
      ++ [ u { sgBounds = [ if j == k then t' else x | (k, x) <- zip [0 :: Int ..] (sgBounds u) ] }
         | (j, t) <- take 2 (zip [0 ..] (sgBounds u))
         , t' <- [ lessSup t ] ++ [ x | x <- take 1 [ onVec (BVecParam r) t | r <- refs ], x `notElem` sgBounds u ] ]

    wrongBodies d u =
      [ d { mdBody = fmap (changeAll f) (mdBody d) }
      | f <- [ nextCall (\args -> [ if j `elem` ps then plusOne a else a | (j, a) <- zip [0 ..] args ]) | ps <- changing ]
             ++ [ nextCall (\args -> [ if j == r then resized a else a | (j, a) <- zip [0 ..] args ]) | r <- take 1 (map siVec (sgTests u)), resized <- [ sliced, pushed ] ]
             ++ [ laxExit ] ]
      -- another test in front of the exit test
      ++ [ d { mdBody = fmap (\b -> MExpr (mRep b) (MIf [(MExpr CEnum (MCtor "False" 0 (Key [])), b)] b)) (mdBody d) } ]
      where
        -- the counter, the end, the step, and each offset, one at a time
        changing = [sgCounter u] : [ [i] | StrideParam i <- [sgEnd u, sgStep u] ] ++ [ [i] | i <- List.nub (concatMap (map fst . siOffsets) (sgTests u)) ]
                   ++ [ [i] | i <- sgFollowers u ++ sgCreepers u ] ++ [ [i] | BoundParam i <- sgFacts u ]
        nextCall f e = case (selfCall d e, mNode e) of { (Just args, MCall g _) -> Just e { mNode = MCall g (f args) }; _ -> Nothing }
        plusOne a = int "add" CI64 [a, MExpr CI64 (MLit (LInt 1))]
        int op cls args = MExpr cls (MCall (MExpr CRef (MKernel ("elm/core:Basics." ++ op) (Key [ByType (TyCon "elm/core:Basics.Int" [])]))) args)
        sliced a = a { mNode = MCall (MExpr CRef (MKernel (vectorKernelId "slice") (Key []))) [MExpr CI64 (MLit (LInt 0)), MExpr CI64 (MLit (LInt 1)), a] }
        pushed a = a { mNode = MCall (MExpr CRef (MKernel (vectorKernelId "push") (Key []))) [MExpr CI64 (MLit (LInt 0)), a] }
        -- `>=` made `>`, `<` made `<=`
        laxExit e =
          case mNode e of
            MIf ((c, a) : bs) f | Just args <- exitArgs "ge" c -> Just e { mNode = MIf ((int "gt" CEnum args, a) : bs) f }
                                | Just args <- exitArgs "le" c, isExit args -> Just e { mNode = MIf ((int "lt" CEnum args, a) : bs) f }
                                | Just args <- exitArgs "lt" c -> Just e { mNode = MIf ((int "le" CEnum args, a) : bs) f }
                                | Just args <- exitArgs "gt" c -> Just e { mNode = MIf ((int "ge" CEnum args, a) : bs) f }
            _ -> Nothing
        exitArgs op c = intKernel op c
        isExit args = case args of { [_, x] -> isCounter x; _ -> False }
        isCounter x = case mNode x of { MLocal m -> Just m == fmap fst (Maybe.listToMaybe (drop (sgCounter u) (mdParams d))); _ -> False }

    -- the copy: called by its origin's callers too, called by the loop itself, one more test missing, another origin
    wrongCopies c u =
      case (sgCopies u, Map.lookup c byId) of
        ((copy, origin) : _, Just d) ->
          -- (a helper that only another helper calls has no such call in the loop)
          [ changed c d { mdBody = fmap (redirect o x) (mdBody d) } | (x, o) <- take 1 [ (x, o) | (x, o) <- sgCopies u, o `elem` maybe [] exprRefs (mdBody d) ] ]
          ++
          [ program { mpClones = [ if mdClone x == copy then x { mdBody = Just (MExpr (mdResult x) (MLetVal "_fault" (MExpr CI64 (MLit (LInt 0))) b)) } else x
                                 | x <- mpClones program, Just b <- [mdBody x] ] }
          , claimed c u { sgCopies = (copy, mdClone d) : drop 1 (sgCopies u) } ]
          -- the helper itself without its test, under its own name: the copy is then no copy of it
          ++ [ changed origin o { mdBody = mdBody x } | Just o <- [Map.lookup origin byId], Just x <- [Map.lookup copy byId] ]
        _ -> []
    redirect from to e =
      case mNode e of
        MGlobal g | g == from -> e { mNode = MGlobal to }
        _ -> mapKids (redirect from to) e

    changeAll f e = case f e of { Just e' -> e'; Nothing -> mapKids (changeAll f) e }
