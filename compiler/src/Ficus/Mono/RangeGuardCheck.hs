{-# OPTIONS_GHC -Wall #-}
{-# LANGUAGE PatternGuards #-}
module Ficus.Mono.RangeGuardCheck
  ( rangeGuardCheck
  , claimErrors
  , Cx(..)
  , context
  , elemType
  , maxOffset
  , constant
  , countedNext
  , indexOf
  , isElem
  , vectorOf
  , provedTest
  , indexTest
  , updateTests
  , selfTailCalls
  , lets
  , knownLets
  , namesApart
  , fastBody
  , fastDef
  , fastProgram
  , rangeMutate
  )
  where


-- RANGE-3: the independent checker of the claims of Ficus.Mono.RangeGuard (docs/RANGE-CHECKS-DESIGN.md), and the fast loop itself.
--
-- A claim (`RangeClaim`, `mpGuards`) is about a self tail loop over a counted range (the state ( k left, x, whole ) of `rangeCounted` and
-- `rangeByCounted` in overlay/Iter.fic). The C generator writes the loop twice: as it is, and as F, the same body without the tests that
-- the claim proves (`fastBody`); the loop goes over to F when one condition holds at its entry (Ficus.Mono.CGen.RangeGuard):
--
--     k > 0, not whole, the step is the claimed literal, and for each claimed vector the first and the last index are in range.
--
-- What is proved here, for each claim, from the body alone (nothing is assumed about the callers or about how the claim was found):
--
--   * STATE: one parameter is the struct (Int, element, Bool), taken apart once by a pattern that binds k, x, whole. Every self tail
--     call passes ( k - 1, x + step, False ) there. It stands, as every claimed test does, behind the loop's own exit test
--     `k == 0 && not whole`. So by induction k >= 1 at each claimed test, and x runs through x0, x0 + step, .. x0 + (k0 - 1) * step.
--   * STEP: a literal, or a parameter that each self tail call passes on (the condition compares it with the literal). Not 0, and not
--     a number whose negation is no Int. A sized element: its additions do not wrap either, as the condition keeps the last element
--     inside the type.
--   * NAMES: a claim is by name, so a claimed name has one meaning in the clone (`knownLets`, `namesApart`).
--   * INDEX: a claimed index name is bound to x (after the type's `toInt` for a sized type) plus a claimed literal offset.
--   * LENGTH: a claimed vector is an owned or borrowed reference parameter; every self tail call passes it, or what `set`, `swap`
--     (and the updates made from them) make of it, at its own position. `push`, `slice`, `append` and calls give no such vector.
--     Each is the vector of a claimed test, as the condition reads its length (so it must be a vector).
--   * Offsets stay within `maxOffset`, so the condition can be computed without overflow.
--
-- The counts: F is checked by Ficus.Mono.RcCheck and Ficus.Mono.HoistCheck like any body (`fastProgram`). Taking a test out leaves one
-- of its two alternatives, and each alternative is balanced; an update keeps its test of the count (`set` becomes `unsafeSet`).


import qualified Data.List as List
import qualified Data.Map.Strict as Map
import qualified Data.Maybe as Maybe
import qualified Data.Set as Set

import Ficus.Mono.Class
import Ficus.Mono.Free (patVars)
import Ficus.Mono.Ir
import Ficus.Mono.Kernel (vectorKernelId)
import qualified Ficus.Mono.Sized as Sized


-- | what the questions about a body need: the claim, the `let`s of the body, the clones that are the identity
data Cx =
  Cx
    { cxClaim :: RangeClaim
    , cxLets :: Map.Map String MExpr
    , cxIdentity :: CloneId -> Bool
    }


context :: Map.Map CloneId MDef -> MDef -> RangeClaim -> Cx
context byId d claim =
  Cx claim (knownLets d) identityClone
  where
    identityClone c =
      case Map.lookup c byId of
        Just (MDef { mdParams = [(p, CI64)], mdKind = Function, mdBody = Just (MExpr _ (MLocal q)) }) -> p == q
        _ -> False


-- | the sized type of the elements; Nothing: Int
elemType :: RangeClaim -> Maybe Sized.Sized
elemType u = List.find ((== rgType u) . Sized.typeName) Sized.allSized


-- | the greatest offset (either way): far from overflow in every step of the condition
maxOffset :: Integer
maxOffset = 2 ^ (31 :: Int)


inInt64 :: Integer -> Bool
inInt64 n = n >= negate (2 ^ (63 :: Int)) && n < 2 ^ (63 :: Int)


typeRange :: Maybe Sized.Sized -> (Integer, Integer)
typeRange t =
  let b = maybe 64 Sized.bitsOf t
  in if maybe True Sized.isSigned t then (negate (2 ^ (b - 1)), 2 ^ (b - 1) - 1) else (0, 2 ^ b - 1)


wrap :: Sized.Sized -> Integer -> Integer
wrap s n =
  let (lo, hi) = typeRange (Just s) in (n - lo) `mod` (hi - lo + 1) + lo


-- EXPRESSIONS


intKernel :: String -> MExpr -> Maybe [MExpr]
intKernel op e =
  case mNode e of
    MCall (MExpr _ (MKernel k key)) args | k == "elm/core:Basics." ++ op, key == Key [ByType (TyCon "elm/core:Basics.Int" [])] -> Just args
    _ -> Nothing


sizedKernel :: MExpr -> Maybe (Sized.Sized, String, [MExpr])
sizedKernel e =
  case mNode e of
    MCall (MExpr _ (MKernel k _)) args | Just (s, op) <- Sized.parseKernelId k, not (Sized.isFloat s) -> Just (s, op, args)
    _ -> Nothing


vecKernel :: MExpr -> Maybe (String, [MExpr])
vecKernel e =
  case mNode e of
    MCall (MExpr _ (MKernel k _)) args -> List.lookup k [ (vectorKernelId n, (n, args)) | n <- ["length", "set", "swap", "unsafeSet", "unsafeSwap"] ]
    _ -> Nothing


isLocal :: String -> MExpr -> Bool
isLocal n e = case mNode e of { MLocal m -> m == n; _ -> False }


isFalse :: MExpr -> Bool
isFalse e = case (mRep e, mNode e) of { (CEnum, MCtor "False" 0 _) -> True; (CEnum, MLit (LInt 0)) -> True; _ -> False }


-- | a local is what its `let` binds it to
resolve :: Cx -> MExpr -> MExpr
resolve cx e = case mNode e of { MLocal n | Just v <- Map.lookup n (cxLets cx) -> resolve cx v; _ -> e }


-- | the value of an Int or sized expression made of literals
constant :: Cx -> MExpr -> Maybe Integer
constant cx e0 =
  let e = resolve cx e0 in
  case mNode e of
    MLit (LInt n) | mRep e == CI64, inInt64 n -> Just n
    MCall (MExpr _ (MGlobal c)) [a] | cxIdentity cx c -> constant cx a
    _ | Just [a] <- intKernel "negate" e, Just n <- constant cx a, inInt64 (negate n) -> Just (negate n)
      | Just (s, "fromInt", [a]) <- sizedKernel e -> fmap (wrap s) (constant cx a)
      | Just (s, "neg", [a]) <- sizedKernel e -> fmap (wrap s . negate) (constant cx a)
    _ -> Nothing


-- | the next state of a counted range: ( k - 1, x + step, False ) -> the type's name and the step's expression
countedNext :: Cx -> String -> String -> MExpr -> Maybe (String, MExpr)
countedNext cx k x e =
  case mNode (resolve cx e) of
    MTuple [k', x', w']
      | Just [a, one] <- intKernel "sub" (resolve cx k'), isLocal k a, constant cx one == Just 1
      , isFalse (resolve cx w') ->
          case (intKernel "add" (resolve cx x'), sizedKernel (resolve cx x')) of
            (Just [a2, s], _) | isLocal x a2 -> Just ("Int", s)
            (_, Just (t, "add", [a2, s])) | isLocal x a2 -> Just (Sized.typeName t, s)
            _ -> Nothing
    _ -> Nothing


-- | is this the element of the range (of a sized type, before its `toInt`)?
isElem :: Cx -> MExpr -> Bool
isElem cx e = case mNode e of { MLocal n -> Set.member n (rgElems (cxClaim cx)); _ -> False }


-- | an Int expression that is the element plus a literal: the literal
indexOf :: Cx -> MExpr -> Maybe Integer
indexOf cx e =
  case mNode e of
    MLocal n -> Map.lookup n (rgIndex (cxClaim cx))
    MCall (MExpr _ (MGlobal c)) [a] | cxIdentity cx c -> indexOf cx a
    _ | Just [a, b] <- intKernel "add" e ->
          case (indexOf cx a, constant cx b, constant cx a, indexOf cx b) of
            (Just i, Just c, _, _) -> Just (i + c)
            (_, _, Just c, Just i) -> Just (i + c)
            _ -> Nothing
      | Just [a, b] <- intKernel "sub" e, Just i <- indexOf cx a, Just c <- constant cx b -> Just (i - c)
      | Just (s, "toInt", [a]) <- sizedKernel e, Just s == elemType (cxClaim cx), isElem cx a -> Just 0
    _ -> Nothing


-- | a vector expression whose length is that of a claimed parameter at the loop's entry: the position of the parameter
vectorOf :: Cx -> MExpr -> Maybe Int
vectorOf cx e =
  case mNode e of
    MLocal n -> Map.lookup n (rgVecs (cxClaim cx))
    MLetVal _ _ b -> vectorOf cx b
    MSeq _ b -> vectorOf cx b
    MDup _ b -> vectorOf cx b
    MDrop _ b -> vectorOf cx b
    MOwn b -> vectorOf cx b
    MIf bs f -> same (f : map snd bs)
    MCase _ bs -> same (map snd bs)
    _ | Just (op, args) <- vecKernel e, op /= "length", v : _ <- reverse args -> vectorOf cx v
    _ -> Nothing
  where
    same es = case List.nub (map (vectorOf cx) es) of { [Just i] -> Just i; _ -> Nothing }


-- | `0 <= i && i < Vector.length v`, the test of `get` and `update`: the index and the vector
indexTest :: MExpr -> Maybe (MExpr, MExpr)
indexTest e =
  case mNode e of
    MIf [(a, b)] f
      | isFalse f
      , Just [zero, i] <- intKernel "le" a, MLit (LInt 0) <- mNode zero
      , Just [j, len] <- intKernel "lt" b
      , Just ("length", [v]) <- vecKernel len
      , MLocal n <- mNode i, isLocal n j -> Just (i, v)
    _ -> Nothing


inBounds :: Cx -> MExpr -> MExpr -> Bool
inBounds cx i v =
  case (indexOf cx i, vectorOf cx v >>= \r -> Map.lookup r (rgRoots (cxClaim cx))) of
    (Just c, Just (lo, hi)) -> lo <= c && c <= hi
    _ -> False


-- | is this condition true whenever F evaluates it?
provedTest :: Cx -> MExpr -> Bool
provedTest cx e = maybe False (uncurry (inBounds cx)) (indexTest e)


-- | the tests inside `set i x v` and `swap i j v`: the indices and the vector
updateTests :: MExpr -> Maybe ([MExpr], MExpr)
updateTests e =
  case vecKernel e of
    Just ("set", [i, _, v]) -> Just ([i], v)
    Just ("swap", [i, j, v]) -> Just ([i, j], v)
    _ -> Nothing


provedUpdate :: Cx -> MExpr -> Bool
provedUpdate cx e = case updateTests e of { Just (is, v) -> all (\i -> inBounds cx i v) is; Nothing -> False }


-- THE FAST LOOP


-- | the body of F: the body without the tests that the claim proves
fastBody :: Cx -> MExpr -> MExpr
fastBody cx e =
  case mNode e of
    MIf bs f ->
      case break (provedTest cx . fst) bs of
        (before, (_, yes) : _) -> again before yes
        _ -> again bs f
    MCall (MExpr r (MKernel k key)) args | provedUpdate cx e ->
      e { mNode = MCall (MExpr r (MKernel (untested k) key)) (map go args) }
    _ -> mapKids go e
  where
    go = fastBody cx
    again [] f = go f
    again bs f = e { mNode = MIf [ (go c, go b) | (c, b) <- bs ] (go f) }
    untested k = if k == vectorKernelId "set" then vectorKernelId "unsafeSet" else vectorKernelId "unsafeSwap"


fastDef :: Map.Map CloneId MDef -> MDef -> RangeClaim -> MDef
fastDef byId d u = d { mdBody = fmap (fastBody (context byId d u)) (mdBody d) }


-- | the program with F in the place of each claimed loop (for RcCheck: F must be balanced and keep the claims of Ficus.Mono.Hoist)
fastProgram :: MProgram -> MProgram
fastProgram program =
  program { mpClones = [ maybe d (fastDef byId d) (Map.lookup (mdClone d) (mpGuards program)) | d <- mpClones program ], mpGuards = Map.empty }
  where byId = Map.fromList [ (mdClone d, d) | d <- mpClones program ]


mapKids :: (MExpr -> MExpr) -> MExpr -> MExpr
mapKids f e =
  e { mNode =
        case mNode e of
          MCall g args -> MCall (f g) (map f args)
          MLam ps b -> MLam ps (f b)
          MIf bs x -> MIf [ (f c, f b) | (c, b) <- bs ] (f x)
          MLetVal n v b -> MLetVal n (f v) (f b)
          MSeq a b -> MSeq (f a) (f b)
          MCase s bs -> MCase (f s) [ (p, f b) | (p, b) <- bs ]
          MAccess x n i -> MAccess (f x) n i
          MUpdate x fs -> MUpdate (f x) [ (n, f v) | (n, v) <- fs ]
          MRecord fs -> MRecord [ (n, f v) | (n, v) <- fs ]
          MTuple xs -> MTuple (map f xs)
          MList xs -> MList (map f xs)
          MDup vs b -> MDup vs (f b)
          MDrop vs b -> MDrop vs (f b)
          MUnpack s c bs b -> MUnpack s c bs (f b)
          MSpec s cs bs t b -> MSpec s cs bs t (f b)
          MReuse t b -> MReuse t (f b)
          MFreeTok t b -> MFreeTok t (f b)
          MOwn b -> MOwn (f b)
          n@(MLit _) -> n
          n@(MLocal _) -> n
          n@(MGlobal _) -> n
          n@(MKernel _ _) -> n
          n@(MCtor _ _ _) -> n }


-- BODIES


lets :: MExpr -> [(String, MExpr)]
lets e = (case mNode e of { MLetVal n v _ -> [(n, v)]; _ -> [] }) ++ concatMap lets (children e)


-- | the `let`s whose name has one meaning in the whole clone: bound by `let` only, and always to the same expression (the paths that
-- `Iter.filter` makes of one loop body each begin with the same `let next = ..`). The names in that expression are looked up in the
-- same way, so they have one meaning too; a name bound otherwise has no entry and is never looked through. Scopes nest, so looking
-- through names ends.
knownLets :: MDef -> Map.Map String MExpr
knownLets d =
  Map.mapMaybeWithKey one (Map.fromListWith (++) [ (n, [v]) | (n, v) <- maybe [] lets (mdBody d) ])
  where
    bound = Map.fromListWith (+) [ (n, 1 :: Int) | n <- map fst (mdParams d) ++ maybe [] binders (mdBody d) ]
    one n vs = case vs of { v : rest | all ((== show v) . show) rest, Map.lookup n bound == Just (length vs) -> Just v; _ -> Nothing }


-- | are the parameters and these names each bound once, and no captured variable bound again?
namesApart :: [String] -> MDef -> [String] -> Bool
namesApart captured d others =
  all ((== Just 1) . (`Map.lookup` bound)) (map fst (mdParams d) ++ others) && not (any (`Map.member` bound) captured)
  where bound = Map.fromListWith (+) [ (n, 1 :: Int) | n <- map fst (mdParams d) ++ maybe [] binders (mdBody d) ]


binders :: MExpr -> [String]
binders e =
  (case mNode e of
     MLetVal n _ _ -> [n]
     MCase _ bs -> concatMap (patVars . fst) bs
     MLam ps _ -> map fst ps
     MUnpack _ _ bs _ -> [ n | (n, _, _) <- bs ]
     MSpec _ _ bs mt _ -> [ n | (n, _, _) <- bs ] ++ Maybe.maybeToList mt
     _ -> [])
  ++ concatMap binders (children e)


-- the sub-expressions that are in tail position when the expression is (those that CGen.Functions.genRet descends into), and the others
tails :: MExpr -> ([MExpr], [MExpr])
tails e =
  case mNode e of
    MIf bs f -> (map snd bs ++ [f], map fst bs)
    MCase s bs -> (map snd bs, [s])
    MLetVal _ v b -> ([b], [v])
    MSeq a b -> ([b], [a])
    MDup _ b -> ([b], [])
    MDrop _ b -> ([b], [])
    MUnpack _ _ _ b -> ([b], [])
    MSpec _ _ _ _ b -> ([b], [])
    MFreeTok _ b -> ([b], [])
    _ -> ([], children e)


-- | the arguments of every self tail call (the jumps back to the head of the loop)
selfTailCalls :: MDef -> [[MExpr]]
selfTailCalls d = maybe [] go (mdBody d)
  where go e = case selfCall d e of { Just args -> [args]; Nothing -> concatMap go (fst (tails e)) }


selfCall :: MDef -> MExpr -> Maybe [MExpr]
selfCall d e =
  case mNode e of
    MCall (MExpr _ (MGlobal c)) args | c == mdClone d, length args == length (mdParams d) -> Just args
    _ -> Nothing


-- THE CHECK


-- | the violations of the claims (empty: every claim is proved)
rangeGuardCheck :: MProgram -> Map.Map CloneId [(String, Class)] -> [String]
rangeGuardCheck program caps =
  [ "range guard check: " ++ maybe "?" mdName d ++ " (c" ++ show n ++ "): " ++ err
  | (c@(CloneId n), u) <- Map.toList (mpGuards program)
  , let d = Map.lookup c byId
  , err <- take 1 (maybe ["no such clone"] (\x -> claimErrors byId caps x u) d) ]
  where byId = Map.fromList [ (mdClone d, d) | d <- mpClones program ]


claimErrors :: Map.Map CloneId MDef -> Map.Map CloneId [(String, Class)] -> MDef -> RangeClaim -> [String]
claimErrors byId caps d u =
  case mdBody d of
    Nothing -> ["a claim on a clone without a body"]
    Just body ->
      [ m | (m, True) <- shape body ] ++ names ++ walk False True body
  where
    cx = context byId d u
    params = mdParams d
    param i = if i >= 0 && i < length params then Just (params !! i) else Nothing
    captured = map fst (Map.findWithDefault [] (mdClone d) caps)
    typ = elemType u
    (tmin, tmax) = typeRange typ
    isInt = rgType u == "Int"
    step = rgStep u

    shape body =
      [ ("a claim on a value", mdKind d /= Function)
      , ("a parameter or a name of the state is bound twice", not (namesApart captured d [rgCount u, rgElem u, rgWhole u]))
      , ("the type of the elements", not isInt && maybe True Sized.isFloat typ)
      , ("the state is not a counted range", case param (rgState u) of { Just (_, CStruct [CI64, CI64, CEnum]) -> False; _ -> True })
      , ("the state is not taken apart once into the claimed names", length (filter id (stateCases body)) /= 1)
      , ("no self tail call", null (selfTailCalls d))
      , ("the step is 0 or outside the type", step == 0 || step < tmin || step > tmax)
      , ("the step has no negation, or is above the greatest Int", step <= negate (2 ^ (63 :: Int)) || step >= 2 ^ (63 :: Int))
      , ("the parameter of the step", case rgStepParam u of { Nothing -> False; Just i -> fmap snd (param i) /= Just CI64 })
      , ("no vector", Map.null (rgRoots u))
      , ("an offset is too large", or [ lo > hi || lo < negate maxOffset || hi > maxOffset | (lo, hi) <- Map.elems (rgRoots u) ])
      , ("a claimed vector is not a reference parameter", or [ fmap snd (param i) /= Just CRef | i <- Map.keys (rgRoots u) ])
      , ("a claimed vector is in no claimed test", not (Set.isSubsetOf (Map.keysSet (rgRoots u)) (Set.fromList (tested body))))
      ]

    -- the parameters that a claimed test knows as vectors (the condition reads the length of these, and of no other)
    tested e =
      [ r | (is, v) <- maybe [] (\(i, v) -> [([i], v)]) (indexTest e) ++ Maybe.maybeToList (updateTests e)
          , all (\i -> inBounds cx i v) is, Just r <- [vectorOf cx v] ]
      ++ concatMap tested (children e)

    stateCases e =
      (case mNode e of
         MCase s [(MPat _ (PTuple [MPat _ (PVar a), MPat _ (PVar b), MPat _ (PVar c)]), _)] ->
           [ fmap fst (param (rgState u)) == localOf s && (a, b, c) == (rgCount u, rgElem u, rgWhole u) ]
         _ -> [])
      ++ concatMap stateCases (children e)
    localOf e = case mNode e of { MLocal n -> Just n; _ -> Nothing }

    names =
      [ "index " ++ n ++ " is not the element plus " ++ show c
      | (n, c) <- Map.toList (rgIndex u)
      , not (isInt && n == rgElem u && c == 0)
      , (Map.lookup n (cxLets cx) >>= indexOf cx) /= Just c ]
      ++
      [ n ++ " is not the element"
      | n <- Set.toList (rgElems u), n /= rgElem u, fmap (isElem cx) (Map.lookup n (cxLets cx)) /= Just True ]
      ++
      [ "vector " ++ n ++ " does not have the length of parameter " ++ show i
      | (n, i) <- Map.toList (rgVecs u)
      , fmap fst (param i) /= Just n
      , (Map.lookup n (cxLets cx) >>= vectorOf cx) /= Just i ]

    -- `live`: behind the exit test, so there is an element (k >= 1); `tl`: in tail position
    walk live tl e
      | provedTest cx e, not live = ["a claimed test stands before the loop's exit test"]
      | provedUpdate cx e, not live = ["a claimed update stands before the loop's exit test"]
      | tl, Just args <- selfCall d e = (if live then [] else ["a self tail call stands before the loop's exit test"]) ++ again args ++ concatMap (walk live False) args
      | otherwise =
          case mNode e of
            MIf ((c, a) : bs) f | isExit c -> walk False False c ++ walk False tl a ++ concat [ walk True False c2 ++ walk True tl b | (c2, b) <- bs ] ++ walk True tl f
            MLam _ b -> walk False False b
            _ -> let (ts, others) = tails e in concatMap (walk live False) others ++ concatMap (walk live tl) ts

    again args =
      (case countedNext cx (rgCount u) (rgElem u) (args !! rgState u) of
         Just (t, s)
           | t /= rgType u -> ["the state goes on at another type"]
           | Just i <- rgStepParam u, Just (p, _) <- param i -> [ "the step is not the claimed parameter, passed on" | not (isLocal p s && isLocal p (args !! i)) ]
           | otherwise -> [ "the step is not " ++ show step | constant cx s /= Just step ]
         Nothing -> ["the next state is not ( k - 1, x + step, False )"])
      ++ [ "the vector at parameter " ++ show i ++ " may have another length in the next turn" | i <- Map.keys (rgRoots u), vectorOf cx (args !! i) /= Just i ]

    isExit c =
      case mNode c of
        MIf [(a, b)] f
          | isFalse f, Just [k, zero] <- intKernel "eq" a, isLocal (rgCount u) k, MLit (LInt 0) <- mNode zero
          , MCall (MExpr _ (MKernel "elm/core:Basics.not" _)) [w] <- mNode b -> isLocal (rgWhole u) w
        _ -> False


-- FAULT INJECTION (FICUS_RC_MUTATE=gN, the tests of the checker): the n-th fault, counting through the claims in order; each must be
-- rejected. The claims are wrong in their step, type, names and vectors, or the body is changed under a claim that was right.
rangeMutate :: Int -> MProgram -> Maybe MProgram
rangeMutate n program =
  case drop n faults of
    f : _ -> Just f
    [] -> Nothing
  where
    byId = Map.fromList [ (mdClone d, d) | d <- mpClones program ]
    faults = concat [ map (claimed c) (wrongClaims d u) ++ map (changed c) (wrongBodies d u) | (c, u) <- Map.toList (mpGuards program), Just d <- [Map.lookup c byId] ]
    claimed c u = program { mpGuards = Map.insert c u (mpGuards program) }
    changed c d = program { mpClones = [ if mdClone x == c then d else x | x <- mpClones program ] }

    wrongClaims d u =
      let cx = context byId d u
          refLets = [ n' | (n', v) <- Map.toList (cxLets cx), mRep v == CI64, indexOf cx v == Nothing ]
          others = [ i | (i, (_, CRef)) <- zip [0 ..] (mdParams d), Map.notMember i (rgRoots u) ]
      in
      [ u { rgStep = if rgStepParam u == Nothing then rgStep u + 1 else 0 }
      , u { rgStep = negate (2 ^ (63 :: Int)) }
      , u { rgType = if rgType u == "Int" then "Word8" else "Int" }
      , u { rgRoots = Map.map (\(lo, hi) -> (lo, hi + 2 * maxOffset + 1)) (rgRoots u) }
      , u { rgCount = rgElem u, rgElem = rgCount u } ]
      ++ [ u { rgIndex = Map.insert i (c + 1) (rgIndex u) } | (i, c) <- take 2 (Map.toList (rgIndex u)) ]
      ++ [ u { rgIndex = Map.insert i 0 (rgIndex u) } | i <- take 1 refLets ]
      ++ [ u { rgVecs = Map.insert (fst (mdParams d !! i)) r (rgVecs u) } | i <- take 1 others, r <- take 1 (Map.keys (rgRoots u)) ]
      ++ [ u { rgRoots = Map.insert i (0, 0) (rgRoots u) } | i <- take 1 others ]
      ++ [ u { rgStepParam = Nothing } | Maybe.isJust (rgStepParam u) ]

    wrongBodies d u =
      [ d { mdBody = fmap (change (nextCall f)) (mdBody d) }
      | f <- [ atArg (rgState u) keepCount, atArg (rgState u) whole ]
             ++ [ atArg i sliced | i <- take 1 (Map.keys (rgRoots u)) ] ]
      ++ [ d { mdBody = fmap (change noExit) (mdBody d) } ]
      where
        resolved = resolve (context byId d u)
        nextCall f e = case selfCall d e of { Just args | MCall g _ <- mNode e -> Just e { mNode = MCall g (f args) }; _ -> Nothing }
        atArg i f args = [ if i == j then f a else a | (j, a) <- zip [0 :: Int ..] args ]
        keepCount a = case mNode (resolved a) of { MTuple (_ : r) -> a { mNode = MTuple (MExpr CI64 (MLocal (rgCount u)) : r) }; _ -> a }
        whole a = case mNode (resolved a) of { MTuple [k, x, _] -> a { mNode = MTuple [k, x, MExpr CEnum (MLocal (rgWhole u))] }; _ -> a }
        sliced a = a { mNode = MCall (MExpr CRef (MKernel (vectorKernelId "slice") (Key []))) [MExpr CI64 (MLit (LInt 0)), MExpr CI64 (MLit (LInt 1)), a] }
        noExit e = case mNode e of
                     MIf [(c, a)] f | MIf [(k0, _)] no <- mNode c, isFalse no, Just [k, _] <- intKernel "eq" k0, isLocal (rgCount u) k -> Just e { mNode = MIf [(c { mNode = MIf [(k0, no)] no }, a)] f }
                     _ -> Nothing
    change f e = case f e of { Just e' -> e'; Nothing -> mapKids (change f) e }
