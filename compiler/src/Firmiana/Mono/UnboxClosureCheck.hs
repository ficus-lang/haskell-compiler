{-# OPTIONS_GHC -Wall #-}
{-# LANGUAGE PatternGuards #-}
module Firmiana.Mono.UnboxClosureCheck
  ( slotsCheck
  , slotsMutate
  )
  where


-- CLO-RET slice 2 (docs/notes/CLO-RET.md, Firmiana.Mono.UnboxClosure): what the generator relies on when it enters a closure's worker in the
-- place of the closure's clone, checked in the counted program (part of Firmiana.Mono.RcCheck, always). The tested call reads slots that
-- `fnr` returned or that `unflat` made of a cell, and cannot tell which; so both must mean the same:
--
--   * a closure's worker returns the layout of the closure's result type, takes the parameters of the clone, and the clone itself is
--     nothing but the cell of the worker's slots (its only callee); so are the layouts of `unflat` and `box` of that type;
--   * `unflat` puts the tag and every field of every constructor where the layout says, and `box` builds every constructor of the
--     same slots: they are followed leaf by leaf, not compared with what the pass would write;
--   * a slots call is `unflat` of a value of the type, and its result is taken apart once, at once, by the only alternative of a case, or
--     is what a worker of the same layout returns. It is not dup'd, stored, captured or passed on. Where it is taken apart, the value is
--     what a call of a function value returns (a worker of version C may return `unflat` of any cell);
--   * `box` is named by no expression, and only the worker of such a closure has a twin.
--
-- The counts themselves are the ordinary rules of RcCheck: `unflat` and `box` are ordinary clones of the program.
--
-- `slotsMutate`: the faults of FIRMIANA_RC_MUTATE=wN, each of which must be rejected.


import qualified Data.List as List
import qualified Data.Map.Strict as Map
import Data.Maybe (isJust, listToMaybe)

import Firmiana.Mono.Class
import Firmiana.Mono.Ir
import Firmiana.Mono.Layout (leavesOf)
import Firmiana.Mono.UnboxClosure (Canon(..), Types, canonOf, typesOf, unknownArgs)
import Firmiana.Mono.UnboxLayout (Ctor(..), Layout(..), lRes, tagName)


slotsCheck :: MProgram -> [String]
slotsCheck program
  | sc == noSlots = []
  | otherwise = map ("rc check: slots: " ++) (concatMap closure (Map.toList (scWorkers sc)) ++ concatMap typed numbers ++ uses)
  where
    sc = mpSlots program
    clones = mpClones program
    byId = Map.fromList [ (mdClone d, d) | d <- clones ]
    types = typesOf program
    numbers = Map.keys (scTypes sc)
    canons = Map.mapMaybe (canonOf types) (scTypes sc)
    layoutOf i = fmap cnLayout (Map.lookup i canons)
    clone c = Map.lookup c byId
    -- the closures
    closure (c, (w, i)) =
      case (clone c, clone w, layoutOf i) of
        (Just d, Just wd, Just lay) ->
          [ mdName d ++ ": " ++ e
          | e <- [ "its result type has another layout than its number" | fmap cnKey (mdResType d >>= canonOf types) /= fmap cnKey (Map.lookup i canons) ]
                 ++ [ "its worker does not return the layout of its type" | mdResult wd /= lRes lay ]
                 ++ [ "its worker has other parameters" | map snd (mdParams wd) /= map snd (mdParams d) ]
                 ++ [ "it does more than build the cell of its worker's slots" | fmap exprRefs (mdBody d) /= Just [w] ]
                 ++ [ "it has a twin of its own" | mdTwin d /= Nothing ]
                 ++ [ "its worker's twin is another function" | Just t <- [mdTwin wd], not (maybe False (twinOf wd) (clone t)) ] ]
        _ -> [ "a closure without its clone, its worker or its type" ]
    twinOf wd t = mdCapsOwned t && mdResult t == mdResult wd && mdParams t == mdParams wd
    -- the two clones of a type
    typed i =
      case (layoutOf i, [ clone u | (u, i') <- Map.toList (scUnflat sc), i' == i ], fmap clone (Map.lookup i (scBox sc))) of
        (Just lay, uns, box) ->
          concat [ maybe [ "an unflat that is not in the program" ] (\d -> [ mdName d ++ ": " ++ e | e <- unflatCheck lay d ]) un | un <- uns ]
          ++ maybe [] (maybe [ "a box that is not in the program" ] (\d -> [ mdName d ++ ": " ++ e | e <- boxCheck lay d ])) box
          ++ [ "a closure returns a type that has no box" | null [ () | Just _ <- [box] ], i `elem` map snd (Map.elems (scWorkers sc)) ]
          ++ [ "a type has two unflats" | length uns > 1 ]
        _ -> [ "a type without a layout" ]
    -- the slots calls
    uses = concat [ [ mdName d ++ ": " ++ e | e <- callsOf sc byId canons types d b ] | d <- clones, Just b <- [mdBody d] ]


-- FOLLOWING THE LEAVES


-- where a leaf of a value comes from
data Leaf
  = From Int Int           -- unflat: leaf j of field i of the constructor; box: slot i (j is 0)
  | Tag Integer
  | Filler
  | Other
  deriving (Eq, Show)


type LeafEnv = Map.Map String [Leaf]


leavesIn :: LeafEnv -> MExpr -> [Leaf]
leavesIn env e =
  case mNode e of
    MLocal n -> Map.findWithDefault (map (const Other) (leavesOf (mRep e))) n env
    MTuple xs -> concatMap (leavesIn env) xs
    MLit (LInt n) | mRep e == CEnum -> [Tag n]
    MLit _ -> [Filler]
    MCtor "#filler" _ _ -> [Filler]
    MOwn x -> leavesIn env x
    _ -> map (const Other) (leavesOf (mRep e))


-- the results of an expression that only binds, takes apart and counts: each with the alternatives (pattern) that lead to it
results :: LeafEnv -> MExpr -> [([MPat], LeafEnv, MExpr)]
results env e =
  case mNode e of
    MDup _ b -> results env b
    MDrop _ b -> results env b
    MUnpack _ _ _ b -> results env b
    MSpec _ _ _ _ b -> results env b
    MFreeTok _ b -> results env b
    MReuse _ _ b -> results env b
    MLetVal n v b -> results (Map.insert n (leavesIn env v) env) b
    MCase s alts -> concat [ [ (p : ps, env', r) | (ps, env', r) <- results (bindPat (mRep s) (leavesIn env s) p env) b ] | (p, b) <- alts ]
    _ -> [([], env, e)]


-- a struct matched by a tuple pattern gives its leaves to the variables; the fields of a constructor are leaves of their own
bindPat :: Class -> [Leaf] -> MPat -> LeafEnv -> LeafEnv
bindPat cls ls p env =
  case (cls, mpNode p) of
    (_, PVar n) -> Map.insert n ls env
    (CStruct fs, PTuple ps) | length fs == length ps -> each (cut fs ls) ps
    (CStruct fs, PRecord rs) -> List.foldl' (\m (i, n, _) -> Map.insert n (concat (take 1 (drop i (cut fs ls)))) m) env rs
    (CRef, PCtor _ _ ps) -> each [ [ From i j | (j, _) <- zip [0 :: Int ..] (leavesOf (mpRep q)) ] | (i, q) <- zip [0 :: Int ..] ps ] ps
    _ -> env
  where
    each parts ps = List.foldl' (\m (part, q) -> bindPat (mpRep q) part q m) env (zip parts ps)
    cut [] _ = []
    cut (f : fs) xs = let n = length (leavesOf f) in take n xs : cut fs (drop n xs)


unflatCheck :: Layout -> MDef -> [String]
unflatCheck lay d =
  case mdBody d of
    Just b | [(_, CRef)] <- mdParams d, paramOwns d == [Owned], mdResult d == lRes lay ->
      let rs = results Map.empty b
          tags = [ t | (ps, _, _) <- rs, t <- take 1 [ t' | MPat CRef (PCtor _ t' _) <- ps ] ]
      in [ "it does not take apart every constructor once" | List.sort tags /= Map.keys (lCtors lay) || length tags /= length rs ]
         ++ concat [ alternative ps env r | (ps, env, r) <- rs ]
    _ -> [ "it is not a function from an owned cell to the slots of its type" ]
  where
    alternative ps env r =
      case [ (n, t, map mpRep qs) | MPat CRef (PCtor n t qs) <- ps ] of
        (n, t, cs) : _ | Just ct <- Map.lookup t (lCtors lay), cName ct == n, cFields ct == cs ->
          let fields = concat [ [ From i j | (j, _) <- zip [0 :: Int ..] (leavesOf c) ] | (i, c) <- zip [0 :: Int ..] cs ]
              at = Map.fromList (zip (cSlots ct) fields)
              want j = if j == lTag lay then Tag (fromIntegral t) else Map.findWithDefault Filler j at
              -- an unused enumeration slot is filled with 0, as the tag 0 is written
              got = [ if x == Tag 0 && j /= lTag lay then Filler else x | (j, x) <- zip [0 :: Int ..] (leavesIn env r) ]
          in [ "the slots of " ++ n ++ " are not those of the layout" | got /= [ want j | (j, _) <- zip [0 :: Int ..] (lAll lay) ] ]
        _ -> [ "a constructor that the layout does not have" ]


boxCheck :: Layout -> MDef -> [String]
boxCheck lay d =
  case (mdBody d, mdParams d) of
    (Just b, [(x, c)]) | c == lRes lay, paramOwns d == [Owned] || null [ () | CRef <- lAll lay ], mdResult d == CRef ->
      let slots = [ From i 0 | (i, _) <- zip [0 :: Int ..] (lAll lay) ]
          rs = results (Map.singleton x slots) b
          tested = [ t | (ps, _, _) <- rs, t <- tagOf ps ]
          rest = Map.keys (lCtors lay) List.\\ tested
          alternative (ps, env, r) =
            case (tagOf ps, rest) of
              ([t], _) -> cell t env r
              ([], [t]) -> cell t env r
              _ -> [ "its last alternative is not that of one constructor" ]
      in [ "it does not build every constructor once" | length rs /= Map.size (lCtors lay) || length (List.nub tested) /= length tested ]
         ++ [ "it does not look at the tag" | Map.size (lCtors lay) > 1, not (looksAtTag (Map.singleton x slots) b) ]
         ++ concatMap alternative rs
    _ -> [ "it is not a function from the owned slots of its type to a cell" ]
  where
    tagOf ps = [ t | MPat CEnum (PCtor _ t _) <- ps ]
    cell t env r =
      let built = case mNode r of
            MCall (MExpr _ (MCtor n t' _)) as -> Just (n, t', concatMap (leavesIn env) as)
            MOwn x | MCtor n t' _ <- mNode x -> Just (n, t', [])
            MCtor n t' _ -> Just (n, t', [])
            _ -> Nothing
      in case (built, Map.lookup t (lCtors lay)) of
           (Just (n, t', ls), Just ct) | n == cName ct, t' == t, ls == [ From j 0 | j <- cSlots ct ] -> []
           _ -> [ "the cell for tag " ++ show t ++ " is not that of the layout" ]
    -- the case that chooses the constructor is on the tag's slot
    looksAtTag env e =
      case mNode e of
        MCase s alts
          | mRep s == CEnum -> leavesIn env s == [From (lTag lay) 0]
          | otherwise -> or [ looksAtTag (bindPat (mRep s) (leavesIn env s) p env) b | (p, b) <- alts ]
        MLetVal n v b -> looksAtTag (Map.insert n (leavesIn env v) env) b
        MDup _ b -> looksAtTag env b
        MDrop _ b -> looksAtTag env b
        MUnpack _ _ _ b -> looksAtTag env b
        _ -> False


-- THE CALLS


callsOf :: SlotClosures -> Map.Map CloneId MDef -> Map.Map Int Canon -> Types -> MDef -> MExpr -> [String]
callsOf sc byId canons types d = tailOf
  where
    boxes = Map.elems (scBox sc)
    slotsCall e =
      case mNode e of
        MCall (MExpr _ (MGlobal u)) as | Just i <- Map.lookup u (scUnflat sc) -> Just (i, as, mRep e)
        _ -> Nothing
    -- the arguments of a slots call: a call of a function value
    argument (i, as, cls) = whole (i, as, cls) ++ [ "unflat of something that is not a call of a function value" | not (all valueCall as) ]
    whole (i, as, cls) =
      [ "a slots call whose class is not that of its type" | Just cls /= fmap (lRes . cnLayout) (Map.lookup i canons) ]
      ++ [ "unflat of more than one value" | length as /= 1 ]
      ++ concatMap inside as
    valueCall e =
      case mNode e of
        MLetVal n v b | givesBack n b -> valueCall v
                      | otherwise -> valueCall b
        MDup _ b -> valueCall b
        MDrop _ b -> valueCall b
        MCall (MExpr _ (MKernel "firmiana:applyOwn" _)) (_ : _ : _) -> mRep e == CRef
        _ -> isJust (unknownArgs byId e)
    givesBack n b = case mNode b of { MDrop vs b' -> n `notElem` map fst vs && givesBack n b'; MLocal n' -> n == n'; _ -> False }
    -- a worker of the type may return the slots
    returns i = fmap cnKey (mdResType d >>= canonOf types) == fmap cnKey (Map.lookup i canons) && fmap (lRes . cnLayout) (Map.lookup i canons) == Just (mdResult d)
    tailOf e =
      case mNode e of
        _ | Just c@(i, _, _) <- slotsCall e -> [ "it returns slots of another type" | not (returns i) ] ++ whole c
        MLetVal n v b
          | Just c@(i, _, _) <- slotsCall v -> if givesBack n b then [ "it returns slots of another type" | not (returns i) ] ++ whole c else argument c ++ ofType c b ++ matched n tailOf b
          | otherwise -> inside v ++ tailOf b
        MCase s alts
          | Just c <- slotsCall s -> argument c ++ concatMap (ofType c . snd) alts ++ single tailOf alts
          | otherwise -> inside s ++ concatMap (tailOf . snd) alts
        MSeq a b -> inside a ++ tailOf b
        MIf bs f -> concat [ inside c ++ tailOf b | (c, b) <- bs ] ++ tailOf f
        MDup _ b -> tailOf b
        MDrop _ b -> tailOf b
        MUnpack _ _ _ b -> tailOf b
        MSpec _ _ _ _ b -> tailOf b
        MFreeTok _ b -> tailOf b
        _ -> inside e
    inside e =
      case mNode e of
        _ | Just c <- slotsCall e -> "the slots of a call are stored or passed on" : argument c
        MGlobal g | Map.member g (scUnflat sc) -> [ "unflat is used as a value" ]
                  | g `elem` boxes -> [ "box is used by the program" ]
        MLetVal n v b | Just c <- slotsCall v -> argument c ++ ofType c b ++ matched n inside b
        MCase s alts | Just c <- slotsCall s -> argument c ++ concatMap (ofType c . snd) alts ++ single inside alts
        _ -> concatMap inside (children e)
    -- the constructors that the alternatives are for (the first test of a tag below the call) are those of the type
    ofType (i, _, _) b =
      [ "the slots of a call are matched as those of another type"
      | (n, t) <- tagTest b, fmap tagName (Map.lookup i canons >>= \cn -> Map.lookup t (lCtors (cnLayout cn))) /= Just n ]
    -- the value `n` of a slots call: after drops of other variables, the scrutinee of a case with one alternative that takes it apart
    matched n go b =
      case mNode b of
        MDrop vs b' | n `notElem` map fst vs -> matched n go b'
        MCase s alts@[(_, x)]
          | MLocal n' <- mNode s, n' == n ->
              [ "the slots of a call are used after they are taken apart" | mentions n (unpacked n x) ] ++ single go alts
        _ -> [ "the slots of a call are not taken apart at once" ]
    unpacked n x = case mNode x of { MUnpack n' _ _ b | n' == n -> b; _ -> x }
    single go alts =
      case alts of
        [(MPat _ (PTuple ps), b)] | all plain ps -> go b
        _ -> [ "the slots of a call are not matched by one tuple pattern" ]
    plain p = case mpNode p of { PVar _ -> True; PWild -> True; _ -> False }


-- the constructors in the test of the tag after a slots call: below what takes the slots apart, counts and binds
tagTest :: MExpr -> [(String, Int)]
tagTest e =
  case mNode e of
    MDup _ b -> tagTest b
    MDrop _ b -> tagTest b
    MUnpack _ _ _ b -> tagTest b
    MCase s [(MPat _ (PTuple _), b)] | mRep s /= CEnum -> tagTest b
    MCase s alts | mRep s == CEnum, MLocal _ <- mNode s -> [ (n, t) | (MPat _ (PCtor n@('#' : _) t []), _) <- alts ]
    _ -> []


mentions :: String -> MExpr -> Bool
mentions n e =
  here || any (mentions n) (children e)
  where
    here =
      case mNode e of
        MLocal n' -> n' == n
        MDup vs _ -> n `elem` map fst vs
        MDrop vs _ -> n `elem` map fst vs
        MUnpack s _ _ _ -> s == n
        _ -> False


-- FAULTS


-- | the n-th fault (from 0), in the program with counts; Nothing: there is no such fault
slotsMutate :: Int -> MProgram -> Maybe MProgram
slotsMutate n program = listToMaybe (drop n (closureFaults ++ cloneFaults ++ callFaults))
  where
    sc = mpSlots program
    clones = mpClones program
    byId = Map.fromList [ (mdClone d, d) | d <- clones ]
    replaced d = program { mpClones = [ if mdClone x == mdClone d then d else x | x <- clones ] }
    slots s = program { mpSlots = s }
    -- a closure gets the number of the next type; the worker of another closure; its clone in the place of the worker
    closureFaults =
      concat [ [ slots sc { scWorkers = Map.insert c (w, i') (scWorkers sc) } | i' <- take 1 [ j | j <- Map.keys (scTypes sc), j /= i ] ]
               ++ [ slots sc { scWorkers = Map.insert c (w', i) (scWorkers sc) } | w' <- take 1 [ x | (x, _) <- Map.elems (scWorkers sc), x /= w ] ]
               ++ [ slots sc { scWorkers = Map.insert c (c, i) (scWorkers sc) } ]
             | (c, (w, i)) <- Map.toList (scWorkers sc) ]
    -- in unflat: the tag of a constructor, two slots of one class; in box: the tag of a cell, two fields of one class
    cloneFaults = concat [ map (\b' -> replaced d { mdBody = Just b' }) (bodyFaults b) | c <- Map.keys (scUnflat sc) ++ Map.elems (scBox sc), Just d <- [Map.lookup c byId], Just b <- [mdBody d] ]
    bodyFaults = everywhere leafFault
    leafFault e =
      case mNode e of
        MTuple xs | (as, x : bs) <- break isTag xs -> [ e { mNode = MTuple (as ++ [bumped x] ++ bs) } ] ++ [ e { mNode = MTuple ys } | ys <- take 1 (swaps xs) ]
        MCall h@(MExpr _ (MCtor k t key)) xs -> [ e { mNode = MCall h { mNode = MCtor k (t + 1) key } xs } ] ++ [ e { mNode = MCall h ys } | ys <- take 1 (swaps xs) ]
        _ -> []
    isTag x = case (mRep x, mNode x) of { (CEnum, MLit (LInt _)) -> True; _ -> False }
    bumped x = case mNode x of { MLit (LInt k) -> x { mNode = MLit (LInt (k + 1)) }; _ -> x }
    swaps xs = [ [ if i == a then y else if i == b then x else z | (i, z) <- ixs ]
               | (a, x) <- ixs, (b, y) <- ixs, a < b, mRep x == mRep y, not (isTag x), not (isTag y), show (mNode x) /= show (mNode y) ]
      where ixs = zip [0 :: Int ..] xs
    -- at a slots call: the slots get a second count that is dropped at once (the counts are right); they are used where the call is not
    -- one of a function value (`unflat` of a cell that is there); the `unflat` is that of another type (where the slots are the result, or
    -- where the tag is tested: a type of one constructor, or one last alternative, does not show it)
    callFaults = concat [ map (\b' -> replaced d { mdBody = Just b' }) (everywhere callFault b ++ atResults otherType b) | d <- clones, not (Map.member (mdClone d) (scUnflat sc)), Just b <- [mdBody d] ]
    callFault e =
      case mNode e of
        MLetVal t v b | isSlots v -> concat [ [ e { mNode = MLetVal t v b' }, e { mNode = MLetVal t (noCall v) b } ] | Just b' <- [twice t (mRep v) b] ]
                                       ++ [ e { mNode = MLetVal t v' b } | not (null (tagTest b)), v' <- otherType v ]
        MCase s alts | isSlots s -> [ e { mNode = MCase (noCall s) alts } ] ++ [ e { mNode = MCase s' alts } | not (null (concatMap (tagTest . snd) alts)), s' <- otherType s ]
        _ -> []
    otherType e =
      case mNode e of
        MCall h as | isSlots e -> [ e { mNode = MCall h { mNode = MGlobal u' } as } | MGlobal u <- [mNode h], u' <- take 1 (sameStruct u ++ [ x | x <- Map.keys (scUnflat sc), x /= u ]) ]
        _ -> []
    -- the types whose slots are the same C struct first: only their constructors differ
    sameStruct u = [ x | x <- Map.keys (scUnflat sc), x /= u, fmap mdResult (Map.lookup x byId) == fmap mdResult (Map.lookup u byId) ]
    isSlots v = case mNode v of { MCall (MExpr _ (MGlobal u)) _ -> Map.member u (scUnflat sc); _ -> False }
    noCall v = case mNode v of { MCall h _ -> v { mNode = MCall h [MExpr CRef (MOwn (MExpr CRef (MCtor "Fault" 0 (Key []))))] }; _ -> v }
    twice t c b =
      case mNode b of
        MDrop vs b' -> fmap (\x -> b { mNode = MDrop vs x }) (twice t c b')
        MCase s [(p, x)] | MUnpack t' _ _ _ <- mNode x, t' == t -> Just b { mNode = MCase s [(p, x { mNode = MDup [(t, c)] (x { mNode = MDrop [(t, c)] x }) })] }
        _ -> Nothing


-- the expression with a fault in one of its results
atResults :: (MExpr -> [MExpr]) -> MExpr -> [MExpr]
atResults f e =
  f e ++
    case mNode e of
      MLetVal n v b | givenBack n b -> [ e { mNode = MLetVal n v' b } | v' <- f v ]
                    | otherwise -> [ e { mNode = MLetVal n v b' } | b' <- atResults f b ]
      MSeq a b -> [ e { mNode = MSeq a b' } | b' <- atResults f b ]
      MIf bs x -> [ e { mNode = MIf bs' x } | bs' <- below bs ] ++ [ e { mNode = MIf bs x' } | x' <- atResults f x ]
      MCase s alts -> [ e { mNode = MCase s alts' } | alts' <- below alts ]
      MDup vs b -> [ e { mNode = MDup vs b' } | b' <- atResults f b ]
      MDrop vs b -> [ e { mNode = MDrop vs b' } | b' <- atResults f b ]
      MUnpack s c bs b -> [ e { mNode = MUnpack s c bs b' } | b' <- atResults f b ]
      MSpec s cs bs t b -> [ e { mNode = MSpec s cs bs t b' } | b' <- atResults f b ]
      MFreeTok t b -> [ e { mNode = MFreeTok t b' } | b' <- atResults f b ]
      _ -> []
  where
    below ps = [ take i ps ++ [(k, x')] ++ drop (i + 1) ps | (i, (k, x)) <- zip [0 :: Int ..] ps, x' <- atResults f x ]
    givenBack n b = case mNode b of { MDrop _ b' -> givenBack n b'; MLocal n' -> n == n'; _ -> False }


-- the expression with one fault in one place, for every place
everywhere :: (MExpr -> [MExpr]) -> MExpr -> [MExpr]
everywhere f e = f e ++ [ e { mNode = node } | node <- below ]
  where
    go = everywhere f
    one xs = [ take i xs ++ [x'] ++ drop (i + 1) xs | (i, x) <- zip [0 :: Int ..] xs, x' <- go x ]
    pairs ps = [ take i ps ++ [(k, x')] ++ drop (i + 1) ps | (i, (k, x)) <- zip [0 :: Int ..] ps, x' <- go x ]
    below =
      case mNode e of
        MCall h as -> [ MCall h' as | h' <- go h ] ++ [ MCall h as' | as' <- one as ]
        MIf bs x -> [ MIf (zip cs' (map snd bs)) x | cs' <- one (map fst bs) ] ++ [ MIf bs' x | bs' <- pairs bs ] ++ [ MIf bs x' | x' <- go x ]
        MLetVal n v b -> [ MLetVal n v' b | v' <- go v ] ++ [ MLetVal n v b' | b' <- go b ]
        MSeq a b -> [ MSeq a' b | a' <- go a ] ++ [ MSeq a b' | b' <- go b ]
        MCase s alts -> [ MCase s' alts | s' <- go s ] ++ [ MCase s alts' | alts' <- pairs alts ]
        MAccess x n i -> [ MAccess x' n i | x' <- go x ]
        MRecord fs -> [ MRecord fs' | fs' <- pairs fs ]
        MTuple xs -> [ MTuple xs' | xs' <- one xs ]
        MList xs -> [ MList xs' | xs' <- one xs ]
        MDup vs b -> [ MDup vs b' | b' <- go b ]
        MDrop vs b -> [ MDrop vs b' | b' <- go b ]
        MOwn b -> [ MOwn b' | b' <- go b ]
        MUnpack s c bs b -> [ MUnpack s c bs b' | b' <- go b ]
        MSpec s cs bs t b -> [ MSpec s cs bs t b' | b' <- go b ]
        MReuse t ks b -> [ MReuse t ks b' | b' <- go b ]
        MFreeTok t b -> [ MFreeTok t b' | b' <- go b ]
        _ -> []
