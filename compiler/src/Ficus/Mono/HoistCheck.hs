{-# OPTIONS_GHC -Wall #-}
{-# LANGUAGE PatternGuards #-}
module Ficus.Mono.HoistCheck
  ( hoistCheck
  , uniqueExpr
  , familyUpdate
  , freshKernel
  , borrowOk
  , vectorArg
  , hoistMutate
  , Pos(..)
  , nonRetaining
  )
  where


-- HOIST-1: the independent checker of the uniqueness claims of Ficus.Mono.Hoist (S6 elisions i and ii, docs/notes/HOIST-1.md).
--
-- A claim (`UniqueClaim`, `mpUnique`) says that the locals in `ucNames` hold a vector whose count is 1 wherever the clone updates it,
-- so the C generator writes the update without testing the count. The checker knows nothing of how the claims were found; it
-- verifies, on the counted program (after Ficus.Mono.Rc, with every `MDup`, `MDrop`, `MOwn` in place), that each claim is a proof:
--
--   * ROOTS: every claimed name is a root or is bound once, by a `let`, to a unique expression (`uniqueExpr`: a claimed name, an
--     update of a unique expression, a fresh vector, or a call of a unique clone whose result is unique). A root is a parameter
--     tested at entry (`ucEntry`), a parameter every caller passes unique (`ucAssumed`), or a `let` of a fresh vector. Roots are owned
--     reference parameters; a clone with an assumed parameter is not a closure (no captured variables).
--   * NO SHARING: a claimed name is never dup'd (`MDup`), never made owned from a view (`MOwn`), never read by something that could
--     keep it (a borrowed argument of anything but a Vector kernel, a captured variable of a lifted function, a case scrutinee, a
--     field of a structure, a closure). It may be updated (consumed), read by a Vector kernel, consumed by an owned parameter or
--     kernel argument, dropped, or returned: after any of these the name is dead (RcCheck: no use after the last consumption).
--   * LOOPS: a self tail call passes a unique expression at every root parameter, so the next turn of the loop (which skips the test
--     at entry) starts with unique roots again.
--   * UNIQUE CLONES: every reference to a clone with an assumed parameter is a full call, in a claimed clone, with unique expressions
--     at the assumed positions; `ucResult` holds only when every exit of the clone is a unique expression.
-- A count can only grow by a dup, an `MOwn` or a holder that borrowed the vector and kept it: the three are excluded, so a name that
-- had count 1 when it was made still has count 1 at its update.


import Control.Monad (forM_, unless, when, zipWithM_)
import qualified Data.List as List
import qualified Data.Map.Strict as Map
import qualified Data.Maybe as Maybe
import qualified Data.Set as Set

import Ficus.Mono.Class
import Ficus.Mono.Free (patVars, freeVars)
import Ficus.Mono.Ir
import Ficus.Mono.Kernel (kernelSig, vectorKernelId)


-- | where the value of an expression goes (see `walk`)
data Pos = PTail | POk | PNo
  deriving (Eq, Show)


-- | the Vector updates that keep a unique vector unique (in place when the count is 1), with the index of the vector argument
familyUpdate :: String -> Maybe Int
familyUpdate k =
  lookup k [ (vectorKernelId n, i) | (n, i) <- [("set", 2), ("swap", 2), ("unsafeSet", 2), ("unsafeSwap", 2), ("push", 1)] ]


-- | the Vector kernels that always return a new vector of their own (count 1)
freshKernel :: String -> Bool
freshKernel k = k `elem` [ vectorKernelId "withCapacity", vectorKernelId "repeat" ]


-- | is the j-th argument of this kernel a vector? (the evidence that a parameter tested at entry is a vector)
vectorArg :: String -> Int -> Bool
vectorArg k j =
  case List.stripPrefix "elm/core:Vector." k of
    Just n -> (n, j) `elem` [ ("length", 0), ("unsafeGet", 1), ("unsafeTake", 1), ("set", 2), ("swap", 2), ("push", 1), ("slice", 2)
                            , ("append", 0), ("append", 1), ("unsafeSet", 2), ("unsafeSwap", 2), ("toList", 0), ("sort", 0)
                            , ("sortPerm", 0), ("sortIdx", 1), ("sortWith", 1) ]
    Nothing -> False


-- | may a unique vector be the j-th argument of this kernel? An owned argument is consumed (the name is dead after it); a borrowed one
-- only when the kernel is a Vector kernel (they never keep what they borrow)
borrowOk :: String -> Key -> Int -> Bool
borrowOk k key j =
  case kernelSig k key of
    Just sg | j < length sg -> (sg !! j == 'o') || (sg !! j == 'b' && "elm/core:Vector." `List.isPrefixOf` k)
    _ -> False


-- | the borrowed reference parameters that a function never keeps (greatest fixpoint): the parameter is only a borrowed argument of a
-- Vector kernel or of a call at such a parameter; it is never returned, stored, dup'd, made owned, captured, or given to anything else.
-- A unique vector given to one of them is still unique after the call.
nonRetaining :: [MDef] -> Map.Map CloneId [(String, Class)] -> Set.Set (CloneId, Int)
nonRetaining clones caps = shrink start
  where
    byId = Map.fromList [ (mdClone d, d) | d <- clones ]
    start = Set.fromList [ (mdClone d, j) | d <- clones, mdKind d == Function, Maybe.isJust (mdBody d)
                                          , (j, ((_, c), o)) <- zip [0 ..] (zip (mdParams d) (paramOwns d)), c == CRef, o == Borrowed ]
    shrink cur =
      let next = Set.filter (keep cur) cur in if next == cur then cur else shrink next
    keep cur (c, j) =
      case Map.lookup c byId of
        Just d | Just b <- mdBody d -> all ok (uses (fst (mdParams d !! j)) b)
          where ok u = case u of { UVec -> True; UCall c2 j2 -> Set.member (c2, j2) cur; UOther -> False }
        _ -> False
    uses p e =
      let isP x = case mNode x of { MLocal n -> n == p; _ -> False }
          capt c = [ UOther | (n, _) <- Map.findWithDefault [] c caps, n == p ]
          argUses f args = [ f j | (j, a) <- zip [0 ..] args, isP a ] ++ concat [ uses p a | a <- args, not (isP a) ]
      in
      case mNode e of
        MLocal n -> [ UOther | n == p ]
        MGlobal c -> capt c
        MCall (MExpr _ (MKernel k key)) args ->
          argUses (\j -> if "elm/core:Vector." `List.isPrefixOf` k && sigAt k key j == Just 'b' then UVec else UOther) args
        MCall (MExpr _ (MGlobal c)) args ->
          capt c ++ argUses (\j -> if j < maybe 0 (length . mdParams) (Map.lookup c byId) && length args <= maybe 0 (length . mdParams) (Map.lookup c byId)
                                     then UCall c j else UOther) args
        MLam _ b -> [ UOther | Map.member p (freeVars caps b) ]
        MDup vs b -> [ UOther | (v, _) <- vs, v == p ] ++ uses p b
        MDrop vs b -> [ UOther | (v, _) <- vs, v == p ] ++ uses p b
        _ -> concatMap (uses p) (children e)
    sigAt k key j = case kernelSig k key of { Just sg | j < length sg -> Just (sg !! j); _ -> Nothing }


data Use = UVec | UCall CloneId Int | UOther


-- | is the value of this expression a unique vector, given the claims and the claimed names of the clone? (the C generator asks this
-- of the vector of an update; the checker of every claimed `let` and root argument)
uniqueExpr :: Map.Map CloneId UniqueClaim -> Set.Set String -> MExpr -> Bool
uniqueExpr claims names = go
  where
    go e =
      case mNode e of
        MLocal n -> Set.member n names
        MCall (MExpr _ (MKernel k _)) args
          | Just i <- familyUpdate k, i < length args -> go (args !! i)
          | freshKernel k -> True
        MCall (MExpr _ (MGlobal c)) args
          | Just u <- Map.lookup c claims, not (null (ucAssumed u)), ucResult u, all (< length args) (ucAssumed u) ->
              all (\i -> go (args !! i)) (ucAssumed u)
        MLetVal _ _ b -> go b
        MSeq _ b -> go b
        MDrop _ b -> go b
        MFreeTok _ b -> go b
        MIf bs f -> all (go . snd) bs && go f
        MCase _ bs -> not (null bs) && all (go . snd) bs
        _ -> False


-- | the violations of the uniqueness claims (empty: every claim is proved). `caps`: the captured variables of each lifted clone.
hoistCheck :: MProgram -> Map.Map CloneId [(String, Class)] -> [String]
hoistCheck program caps =
  [ "hoist check: " ++ mdName d ++ " (c" ++ show n ++ "): " ++ err
  | d <- mpClones program, let CloneId n = mdClone d
  , err <- take 1 (checkClone d) ]
  where
    claims = mpUnique program
    byId = Map.fromList [ (mdClone d, d) | d <- mpClones program ]
    nr = if Map.null claims then Set.empty else nonRetaining (mpClones program) caps
    assumedClone c = maybe False (not . null . ucAssumed) (Map.lookup c claims)
    checkClone d =
      case (Map.lookup (mdClone d) claims, mdBody d) of
        (Nothing, Just b) -> [ "reference to the unique clone c" ++ show c ++ " from a clone without a claim"
                             | CloneId c <- exprRefs b, assumedClone (CloneId c) ]
        (Nothing, Nothing) -> []
        (Just _, Nothing) -> [ "a claim on a clone without a body" ]
        (Just u, Just b) -> either (: []) (const []) (checkClaim d u b)

    checkClaim d u b =
      do  let params = mdParams d
              owns = paramOwns d
              roots = ucEntry u ++ ucAssumed u
              names = ucNames u
              rootNames = Set.fromList [ fst (params !! i) | i <- roots ]
              binders = concatMap fst (allBinders b)
              letBound = [ n | (ns, True) <- allBinders b, n <- ns ]
          when (mdKind d /= Function) (Left "a claim on a value")
          forM_ roots $ \i ->
            do  when (i < 0 || i >= length params) (Left ("no parameter " ++ show i))
                when (snd (params !! i) /= CRef) (Left ("parameter " ++ fst (params !! i) ++ " is not a reference"))
                when (owns !! i /= Owned) (Left ("parameter " ++ fst (params !! i) ++ " is borrowed"))
          when (List.nub roots /= roots) (Left "a parameter is a root twice")
          when (not (null (ucAssumed u)) && not (null (Map.findWithDefault [] (mdClone d) caps)))
            (Left "a unique clone with captured variables")
          forM_ (Set.toList names) $ \n ->
            do  let isRoot = Set.member n rootNames
                    nParam = length (filter ((== n) . fst) params)
                    nBound = length (filter (== n) binders)
                    nLet = length (filter (== n) letBound)
                unless ((isRoot && nParam == 1 && nBound == 0) || (not isRoot && nParam == 0 && nBound == 1 && nLet == 1))
                  (Left ("claimed name " ++ n ++ " is not a root nor bound once by a let"))
          forM_ (ucDispatch u) $ \cu ->
            case (Map.lookup cu claims, Map.lookup cu byId) of
              (Just uu, Just du)
                | List.sort (ucAssumed uu) == List.sort (ucEntry u), not (null (ucEntry u)), Set.null names
                , map snd (mdParams du) == map snd params, ucDispatch uu == Nothing -> Right ()
              _ -> Left ("the loop goes over to c" ++ show (cid cu) ++ ", which is not its unique clone")
          forM_ (ucEntry u) $ \i ->
            unless (Set.member (mdClone d, i) evidence) (Left ("parameter " ++ fst (params !! i) ++ " is tested at entry but not seen to be a vector"))
          walk d u PTail b
          when (ucResult u) (mapM_ (\x -> unless (uniqueExpr claims names x) (Left "an exit is not unique (ucResult)")) (exits d b))

    -- the use rules (see the header). `pos`: where the value of the expression goes: returned (PTail; a self call there is the loop),
    -- consumed (POk: an owned argument, the vector of an update, a borrowed argument of a Vector kernel, a `let`), or elsewhere
    -- (PNo). The last part of a container (a branch, the body of a `let`) is in the position of the container.
    walk :: MDef -> UniqueClaim -> Pos -> MExpr -> Either String ()
    walk d u pos e =
      let names = ucNames u
          isName x = case mNode x of { MLocal n -> Set.member n names; _ -> False }
          at ok = walk d u (if ok then POk else PNo)
          plain = at False
          fin = walk d u pos
          capsHit c = [ n | (n, _) <- Map.findWithDefault [] c caps, Set.member n names ]
      in
      case mNode e of
        MLocal n -> when (pos == PNo && isName e) (Left ("unique " ++ show n ++ " in a position that may share it"))
        MLit _ -> Right ()
        MKernel _ _ -> Right ()
        MCtor _ _ _ -> Right ()
        MGlobal c ->
          do  when (assumedClone c) (Left ("unique clone c" ++ show (cid c) ++ " used as a value"))
              unless (null (capsHit c)) (Left ("unique " ++ show (capsHit c) ++ " captured by c" ++ show (cid c)))
        MCall (MExpr _ (MKernel k key)) args ->
          zipWithM_ (\j a -> at (borrowOk k key j) a) [0 ..] args
        MCall (MExpr _ (MGlobal c)) args ->
          case Map.lookup c byId of
            Nothing -> Left ("call of an unknown clone c" ++ show (cid c))
            Just callee ->
              do  let n = length (mdParams callee)
                      owns = paramOwns callee
                      selfTail = pos == PTail && c == mdClone d && length args == n
                  unless (null (capsHit c)) (Left ("unique " ++ show (capsHit c) ++ " captured by c" ++ show (cid c)))
                  forM_ (Map.lookup c claims) $ \cu -> when (not (null (ucAssumed cu))) $
                    do  when (length args /= n) (Left ("unique clone c" ++ show (cid c) ++ " not fully applied"))
                        forM_ (ucAssumed cu) $ \i ->
                          unless (uniqueExpr claims names (args !! i))
                            (Left ("argument " ++ show i ++ " of the unique clone c" ++ show (cid c) ++ " is not unique"))
                  when selfTail $       -- (a dispatching loop's own body is the checked one: its unique clone carries the invariant)
                    forM_ ((if ucDispatch u == Nothing then ucEntry u else []) ++ ucAssumed u) $ \i ->
                      unless (uniqueExpr claims names (args !! i))
                        (Left ("the loop passes a value that is not unique at root parameter " ++ show i))
                  zipWithM_ (\j a -> at (j < n && length args <= n && (owns !! j == Owned || Set.member (c, j) nr)) a) [0 ..] args
        MCall f@(MExpr _ (MCtor _ _ _)) args ->
          do  plain f
              mapM_ (at True) args            -- the fields of a constructor are owned: the vector is consumed
        MCall f args ->
          do  plain f
              mapM_ plain args
        MLam _ body ->
          let hit = [ n | n <- Map.keys (freeVars caps body), Set.member n names ] in
          unless (null hit) (Left ("unique " ++ show hit ++ " captured by a closure"))
        MIf bs f ->
          do  mapM_ (\(c, x) -> plain c >> fin x) bs
              fin f
        MLetVal n v body ->
          do  when (Set.member n names && not (uniqueExpr claims names v))
                (Left ("claimed " ++ n ++ " is bound to a value that is not unique"))
              at True v
              fin body
        MSeq a b2 -> plain a >> fin b2
        MCase s bs ->
          do  plain s
              mapM_ (fin . snd) bs
        MAccess r _ _ -> plain r
        MUpdate r fs -> plain r >> mapM_ (at True . snd) fs
        MRecord fs -> mapM_ (at True . snd) fs
        MTuple xs -> mapM_ (at True) xs
        MList xs -> mapM_ (at True) xs
        MDup vs body ->
          do  let hit = [ v | (v, _) <- vs, Set.member v names ]
              unless (null hit) (Left ("unique " ++ show hit ++ " is dup'd"))
              fin body
        MDrop _ body -> fin body
        MUnpack s _ _ body ->
          do  when (Set.member s names) (Left ("unique " ++ s ++ " unpacked"))
              fin body
        MSpec s _ _ _ body ->
          do  when (Set.member s names) (Left ("unique " ++ s ++ " specialized"))
              fin body
        MReuse t body ->
          do  when (Set.member t names) (Left ("unique " ++ t ++ " is a reuse token"))
              at True body
        MFreeTok t body ->
          do  when (Set.member t names) (Left ("unique " ++ t ++ " is a token"))
              fin body
        MOwn x ->
          if isName x then Left ("unique " ++ show (localOf x) ++ " made owned again") else plain x

    cid (CloneId n) = n

    -- the parameters seen to be vectors (least fixpoint): the parameter itself is a vector argument of a Vector kernel, or is passed
    -- at an assumed position of a unique clone whose parameter there is seen to be a vector
    evidence = grow Set.empty
      where
        grow ev = let ev' = Set.fromList [ (mdClone d, i) | d <- mpClones program, Map.member (mdClone d) claims, Just b <- [mdBody d]
                                                          , (i, (p, _)) <- zip [0 ..] (mdParams d)
                                                          , seen ev p b || dispatched ev (mdClone d) i ]
                  in if ev' == ev then ev else grow ev'
        -- a dispatching loop's parameter is the same parameter of its unique clone
        dispatched ev c i = case Map.lookup c claims >>= ucDispatch of { Just cu -> Set.member (cu, i) ev; Nothing -> False }
        seen ev p e =
          (case mNode e of
             MCall (MExpr _ (MKernel k _)) args -> or [ vectorArg k j | (j, MExpr _ (MLocal x)) <- zip [0 ..] args, x == p ]
             MCall (MExpr _ (MGlobal c)) args | Just cu <- Map.lookup c claims ->
               or [ Set.member (c, j) ev | (j, MExpr _ (MLocal x)) <- zip [0 ..] args, x == p, j `elem` ucAssumed cu ]
             _ -> False)
          || any (seen ev p) (children e)
    localOf x = case mNode x of { MLocal n -> n; _ -> "?" }

    -- the exits of a clone: the expressions in tail position that are not a self tail call
    exits d = go
      where
        n = length (mdParams d)
        go e =
          case mNode e of
            MIf bs f -> concatMap (go . snd) bs ++ go f
            MCase _ bs -> concatMap (go . snd) bs
            MLetVal _ _ b -> go b
            MSeq _ b -> go b
            MDup _ b -> go b
            MDrop _ b -> go b
            MUnpack _ _ _ b -> go b
            MSpec _ _ _ _ b -> go b
            MFreeTok _ b -> go b
            MCall (MExpr _ (MGlobal c)) args | c == mdClone d && length args == n -> []
            _ -> [e]


-- | every binder of an expression: the names, and whether a `let` binds them
allBinders :: MExpr -> [([String], Bool)]
allBinders e =
  here ++ concatMap allBinders (children e)
  where
    here =
      case mNode e of
        MLetVal n _ _ -> [([n], True)]
        MCase _ bs -> [ (patVars p, False) | (p, _) <- bs ]
        MLam ps _ -> [(map fst ps, False)]
        MUnpack _ _ bs _ -> [([ n | (n, _, _) <- bs ], False)]
        MSpec _ _ bs _ _ -> [([ n | (n, _, _) <- bs ], False)]
        _ -> []


-- FAULT INJECTION (FICUS_RC_MUTATE=hN, the tests of the checker): the n-th fault, counting through the claims in order; each must be
-- rejected. For every claim: (1) each root forgotten (its names are kept: they have no root), (2) each root dup'd and dropped at the
-- start of the body (the counts balance, so RcCheck accepts it, but the vector is shared), (3) a `let` of a reference that is not
-- unique added to the names (when there is one).
hoistMutate :: Int -> MProgram -> Maybe MProgram
hoistMutate k program =
  case drop k faults of
    f : _ -> Just (f program)
    [] -> Nothing
  where
    byId = Map.fromList [ (mdClone d, d) | d <- mpClones program ]
    faults =
      concat
        [ [ \p -> p { mpUnique = Map.insert c u { ucEntry = List.delete i (ucEntry u), ucAssumed = List.delete i (ucAssumed u) } (mpUnique p) }
          | i <- ucEntry u ++ ucAssumed u ]
          ++ [ \p -> p { mpClones = map (dupDrop c (fst (mdParams d !! i))) (mpClones p) } | ucDispatch u == Nothing, i <- ucEntry u ++ ucAssumed u ]
          ++ take 1 [ \p -> p { mpUnique = Map.insert c u { ucNames = Set.insert n (ucNames u) } (mpUnique p) }
                    | Just b <- [mdBody d], (n, v) <- refLets b, not (Set.member n (ucNames u))
                    , not (uniqueExpr (mpUnique program) (ucNames u) v) ]
        | (c, u) <- Map.toList (mpUnique program), Just d <- [Map.lookup c byId] ]
    dupDrop c v d =
      if mdClone d /= c then d
      else d { mdBody = fmap (\b -> MExpr (mRep b) (MDup [(v, CRef)] (MExpr (mRep b) (MDrop [(v, CRef)] b)))) (mdBody d) }
    refLets e =
      (case mNode e of { MLetVal n v _ | mRep v == CRef -> [(n, v)]; _ -> [] }) ++ concatMap refLets (children e)
