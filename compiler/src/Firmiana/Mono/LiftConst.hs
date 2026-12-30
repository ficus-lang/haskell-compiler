{-# OPTIONS_GHC -Wall #-}
{-# LANGUAGE PatternGuards #-}
module Firmiana.Mono.LiftConst
  ( liftOn
  , liftRun
  , liftProgram
  , kernelAllowed
  , mapChildren
  )
  where


-- Firmiana LIFT-const (docs/LIFT-CONST-NOTE.md): a closed, total and cheap expression in a function body that allocates becomes a top
-- level value, built once by `fmn_init`; the site reads the global.
--
--   * Closed: no free local (`Free.freeVars`, so also no lifted function that captures one); a let variable bound to a global value
--     (a lifted one, or one that was) counts as that global.
--   * Total and cheap (`shape`): literals, globals (a function used as a value is a closure: its code does not run), constructors,
--     records, tuples, lists, let, if, case, partial applications of functions (a closure: the body does not run), and calls with
--     exactly their arguments of builders, constructors and the kernels of `kernelAllowed`. A builder is a function whose body is total and cheap, its parameters allowed; the least fixpoint, so a function
--     on a cycle never is one. The work (nodes, builders unfolded) is at most `workLimit`, and what it builds (the bytes of strings,
--     the cells of lists: Firmiana.Mono.LiftBytes) at most 64 KB, so that a branch never taken cannot make `fmn_init` build a huge value.
--   * Worth it: the class holds a reference and the expression allocates (a call or a non-empty list).
--   * Equal expressions (binders renamed) share one value, also with the values of Known's rule F (`known$float`).
--   * Not the slots that a call of `unflat` gives (CLO-FIX1): only its argument, or a larger expression that takes them apart.
--   * Not a constant that holds a Float (Firmiana.Mono.LiftFloat, rev 775): neither lifted nor shared, so that `==` on two literals is not the identity shortcut.
--   * Order of initialisation: a lifted value goes right after the last value its evaluation reads (through builders), else first.
--     A value whose initialisation may reach the value (any reference, through functions and values; member clones of the `==`,
--     `compare` and `hash` helpers count as reached by the first value) must come after it; an expression whose value cannot be
--     placed so is not lifted (refused "order") and the pass runs again without it.
--
-- Runs after Unbox and before Twin and Rc (Make.hs), and on the specializer's output with --no-rc. Switches: FIRMIANA_NO_LIFT=1 returns
-- the program unchanged; FIRMIANA_LIFT_STATS=1 (read by Make.hs) prints the lifted and refused expressions; FIRMIANA_LIFT_WORK=n the work limit.


import Control.Monad (forM)
import Control.Monad.State.Strict (State, get, gets, modify', put, runState)
import Data.Functor.Identity (Identity(..))
import qualified Data.Graph as Graph
import qualified Data.List as List
import qualified Data.Map.Strict as Map
import Data.Maybe (fromMaybe, mapMaybe)
import qualified Data.Set as Set
import System.Environment (lookupEnv)
import System.IO.Unsafe (unsafePerformIO)
import Text.Read (readMaybe)

import Firmiana.DevBuild (production)
import Firmiana.Mono.Class
import Firmiana.Mono.Free (captures, freeVars, patVars, refClass)
import Firmiana.Mono.Ir
import Firmiana.Mono.LiftBytes (heldSize, sizeLimit)
import Firmiana.Mono.LiftFloat (floatClones, hasFloat)
import Firmiana.Mono.LiftPlace (placeAfter)
import qualified Firmiana.Mono.Sized as Sized


liftOn :: () -> Bool
liftOn () =
  production () && liftOnEnv


{-# NOINLINE liftOnEnv #-}
liftOnEnv :: Bool
liftOnEnv = unsafePerformIO (fmap (/= Just "1") (lookupEnv "FIRMIANA_NO_LIFT"))

{-# NOINLINE workLimit #-}
workLimit :: Int
workLimit = unsafePerformIO (fmap (fromMaybe 2000 . (>>= readMaybe)) (lookupEnv "FIRMIANA_LIFT_WORK"))


-- | the pass
liftProgram :: MProgram -> MProgram
liftProgram = fst . liftRun


-- | the pass and its report (lines for FIRMIANA_LIFT_STATS; empty when the pass is off)
liftRun :: MProgram -> (MProgram, [String])
liftRun prog
  | not (liftOn ()) = (prog, [])
  | otherwise = rounds (1 :: Int) Set.empty
  where
    -- equal rule F values first: one of each
    fl0 = floatClones (mpClones prog)
    (prog0, nShared) = shareFloats fl0 prog
    clones0 = mpClones prog0
    fl1 = floatClones clones0
    byId0 = Map.fromList [ (mdClone d, d) | d <- clones0 ]
    caps = captures clones0
    (builders, whyNot) = builderTable byId0
    floatKeys = Map.fromList [ (canon b, mdClone d) | d <- clones0, mdName d == floatName, Just b <- [mdBody d], not (hasFloat fl0 b) ]
    next0 = 1 + maximum (0 : [ n | d <- clones0, let CloneId n = mdClone d ])
    rounds k banned =
      let fx = Fx byId0 caps builders whyNot banned fl1 (Map.keysSet (scUnflat (mpSlots prog)))
          (rewritten, st) = runState (mapM (rewriteClone fx) clones0) (St next0 floatKeys [] [] [] Map.empty)
          news = reverse (sNew st)
          late = orderCheck prog0 rewritten news builders
      in if not (null late) && k < 20
           then rounds (k + 1) (Set.union banned (Set.fromList [ canon b | d <- news, mdClone d `elem` late, Just b <- [mdBody d] ]))
           else
             let out = if null late then placeAll rewritten news builders else clones0
                 report = [ "lifted " ++ show (length (sLog st)) ++ " sites into " ++ show (length news) ++ " values, "
                            ++ show (length (sRefused st)) ++ " refused, " ++ show nShared ++ " rule F values shared, rounds " ++ show k ]
                          ++ [ "lift-order-fallback" | not (null late) ]
                          ++ reverse (sLog st) ++ reverse (sRefused st)
             in (prog0 { mpClones = out }, report)


floatName :: String
floatName = "known$float"


-- READ ONLY FACTS

data Fx = Fx
  { fById :: Map.Map CloneId MDef
  , fCaps :: Map.Map CloneId [(String, Class)]
  , fBuild :: Map.Map CloneId Int          -- builders and their work
  , fWhy :: CloneId -> String               -- why a function is not a builder
  , fBanned :: Set.Set String               -- expressions (canonical) that cannot be placed in the order
  , fFloat :: Set.Set CloneId               -- clones that mention a Float (LiftFloat)
  , fUnflat :: Set.Set CloneId              -- the `unflat` clones (Firmiana.Mono.UnboxClosure)
  }


data St = St
  { sNext :: Int
  , sKeys :: Map.Map String CloneId        -- canonical expression -> its value
  , sNew :: [MDef]                         -- lifted values, newest first
  , sLog :: [String]
  , sRefused :: [String]
  , sNewIds :: Map.Map CloneId Class       -- the lifted values and their classes
  }

type L = State St


-- the shape of an expression: the first reason it is not total and cheap, the functions it calls (with all their arguments), its size
data Shape = Shape { shWhy :: Maybe String, shCalls :: [CloneId], shSize :: Int }


shape :: Map.Map CloneId MDef -> MExpr -> Shape
shape byId = go
  where
    ok = Shape Nothing [] 1
    bad why = Shape (Just why) [] 1
    join here parts = Shape (firstJust (shWhy here : map shWhy parts)) (shCalls here ++ concatMap shCalls parts) (shSize here + sum (map shSize parts))
    firstJust xs = case [ x | Just x <- xs ] of { x : _ -> Just x; [] -> Nothing }
    go e =
      case mNode e of
        MLit _ -> ok
        MLocal _ -> ok
        MGlobal _ -> ok                   -- a value read, or a closure (its code does not run)
        MCtor _ _ _ -> ok
        MKernel k _ -> bad ("kernel " ++ k ++ " as a value")
        MCall h as -> join (callee h as) (map go as)
        MLam _ _ -> bad "lambda"
        MIf _ _ -> join ok (map go (children e))
        MLetVal _ _ _ -> join ok (map go (children e))
        MSeq _ _ -> join ok (map go (children e))
        MCase _ _ -> join ok (map go (children e))
        MAccess _ _ _ -> join ok (map go (children e))
        MUpdate _ _ -> join ok (map go (children e))
        MRecord _ -> join ok (map go (children e))
        MTuple _ -> join ok (map go (children e))
        MList _ -> join ok (map go (children e))
        _ -> bad "counted node"
    callee h as =
      case mNode h of
        MCtor _ _ _ -> ok
        MGlobal c
          | Just d <- Map.lookup c byId, mdKind d == Function ->
              if length as == length (mdParams d) then Shape Nothing [c] 1
              -- a partial application only builds a closure: the body does not run
              else if length as < length (mdParams d) then ok
              else bad ("more arguments than parameters: " ++ mdName d)
          | Just d <- Map.lookup c byId -> bad ("call of the value " ++ mdName d)
          | otherwise -> bad "call of an unknown clone"
        MKernel k key | kernelAllowed k key as -> ok
                      | otherwise -> bad ("kernel " ++ k)
        _ -> bad "call of a local function"


-- | the kernels a lifted expression may call: total (no crash, no endless loop), no effect, no mutable result
kernelAllowed :: String -> Key -> [MExpr] -> Bool
kernelAllowed k (Key key) args
  | Just op <- List.stripPrefix "elm/core:Basics." k =
      op `elem` ["add", "sub", "mul", "fdiv", "negate", "toFloat", "round", "floor", "ceiling", "truncate", "not", "and", "or", "xor", "append"]
      || (op `elem` ["eq", "neq", "lt", "gt", "le", "ge", "compare", "max", "min"] && comparable)
  | Just op <- List.stripPrefix "elm/core:Bitwise." k = op `elem` ["and", "or", "xor", "complement", "shiftLeftBy", "shiftRightBy", "shiftRightZfBy"]
  | Just (_, op) <- Sized.parseKernelId k =
      op `elem` ["add", "sub", "mul", "neg", "abs", "fromInt", "toInt", "and", "or", "xor", "complement", "shiftLeftBy", "shiftRightBy"
                , "shiftRightZfBy", "toFloat"]
      || (op `elem` ["eq", "neq", "lt", "gt", "le", "ge", "compare", "max", "min"] && comparable)
  | otherwise = k `elem` ["elm/core:List.cons", "elm/core:String.append", "elm/core:String.cons", "elm/core:Char.toCode", "elm/core:Char.fromCode"]
  where
    -- `==` and `compare` crash on functions: only at scalars and String
    comparable = all (\a -> mRep a `elem` [CI64, CF64, CU32, CEnum, CUnit]) args
                 || key == [ByType (TyCon "elm/core:String.String" [])]


-- | the builders (least fixpoint: a function joins when its body is total and cheap and every function it calls is a builder) with
-- their work, and why the others are not builders
builderTable :: Map.Map CloneId MDef -> (Map.Map CloneId Int, CloneId -> String)
builderTable byId = (table, why)
  where
    shapes = Map.fromList [ (mdClone d, shape byId b) | d <- Map.elems byId, mdKind d == Function, Just b <- [mdBody d] ]
    cands = [ (c, s) | (c, s) <- Map.toList shapes, shWhy s == Nothing ]
    table = grow Map.empty
    grow t =
      let more = [ (c, w) | (c, s) <- cands, not (Map.member c t), all (`Map.member` t) (shCalls s)
                          , let w = shSize s + sum [ t Map.! g | g <- shCalls s ], w <= workLimit ]
      in if null more then t else grow (Map.union t (Map.fromList more))
    why c = whyFrom Set.empty c
    whyFrom seen c =
      case Map.lookup c shapes of
        Nothing -> "no body"
        Just s
          | Just r <- shWhy s -> r
          | Set.member c seen -> "recursion"
          | (g : _) <- [ g | g <- shCalls s, not (Map.member g table) ] ->
              if Set.member g seen || g == c then "recursion (" ++ nameOf g ++ ")"
              else "calls " ++ nameOf g ++ ": " ++ whyFrom (Set.insert c seen) g
          | otherwise -> "work over " ++ show workLimit
    nameOf g = maybe "?" mdName (Map.lookup g byId)


-- THE REWRITE

rewriteClone :: Fx -> MDef -> L MDef
rewriteClone fx d
  | mdKind d == Function, Just b <- mdBody d =
      do  b' <- rw fx d Map.empty (annotate (fCaps fx) b)
          return d { mdBody = Just b' }
  | otherwise = return d


-- an expression with what the rewrite asks of every node, computed once (bottom up): its free locals, whether it refers to a lifted
-- function that captures variables, whether it allocates; `aKids` are its children in the order of `children`
data A = A { aExpr :: MExpr, aFree :: Set.Set String, aCapRef :: Bool, aAlloc :: Bool, aKids :: [A] }


annotate :: Map.Map CloneId [(String, Class)] -> MExpr -> A
annotate caps e =
  let kids = map (annotate caps) (children e)
      below = Set.unions (map aFree kids)
      free = case (mNode e, kids) of
        (MLocal n, _) -> Set.singleton n
        (MLetVal n _ _, [v, b]) -> Set.union (aFree v) (Set.delete n (aFree b))
        (MCase _ bs, s : bks) -> Set.unions (aFree s : [ foldr Set.delete (aFree k) (patVars p) | ((p, _), k) <- zip bs bks ])
        (MLam ps _, [b]) -> foldr (Set.delete . fst) (aFree b) ps
        _ -> below
      capRef = case mNode e of
        MGlobal c -> not (null (Map.findWithDefault [] c caps))
        _ -> any aCapRef kids
      alloc = case mNode e of
        MCall _ _ -> True
        MList (_ : _) -> True
        _ -> any aAlloc kids
  in A e free capRef alloc kids


-- `env`: the let variables in scope that hold a global value (the value and its class)
rw :: Fx -> MDef -> Map.Map String (CloneId, Class) -> A -> L MExpr
rw fx owner env a
  | closed && worth && not (givesSlots [] e) =
      let body = substAliases env e
          s = shape (fById fx) body
          key = canon body
      in case (shWhy s, [ g | g <- shCalls s, not (Map.member g (fBuild fx)) ]) of
           (Just why, _) -> refuse why
           _ | hasFloat (fFloat fx) body -> refuse "holds a Float"
           (_, g : _) -> refuse ("calls " ++ name g ++ ": " ++ fWhy fx g)
           _ | work s > workLimit -> refuse ("work over " ++ show workLimit)
             | heldSize (`Map.member` fBuild fx) (fById fx) body > sizeLimit -> refuse ("size over " ++ show sizeLimit)      -- R2c-small 1: bytes of strings, cells of lists
             | Set.member key (fBanned fx) -> refuse "order"
             | otherwise -> lift body key
  | otherwise = descend
  where
    e = aExpr a
    -- no free local but let variables that hold a global, and no lifted function that captures (it names its owner's variables)
    closed = not (aCapRef a) && all (`Map.member` env) (Set.toList (aFree a))
    worth = refClass (mRep e) && aAlloc a
    -- CLO-FIX1: the slots of an `unflat` call are matched at once or returned by a worker (UnboxClosureCheck), never a value of their own; its
    -- argument, the cell, may be lifted. A larger expression that takes the slots apart gives something else, and may be lifted whole.
    givesSlots held x =      -- held: the let variables of such slots
      case mNode x of
        MCall (MExpr _ (MGlobal u)) _ -> Set.member u (fUnflat fx)
        MLocal n -> n `elem` held
        MLetVal n v b -> givesSlots (if givesSlots held v then n : held else filter (/= n) held) b
        MSeq _ b -> givesSlots held b
        MIf bs f -> any (givesSlots held . snd) bs || givesSlots held f
        MCase _ alts -> any (givesSlots held . snd) alts
        _ -> False
    work s = shSize s + sum [ fBuild fx Map.! g | g <- shCalls s ]
    name g = maybe "?" mdName (Map.lookup g (fById fx))
    refuse :: String -> L MExpr
    refuse why =
      do  modify' (\st -> st { sRefused = ("refuse " ++ mdName owner ++ ": " ++ describe e ++ ": " ++ why) : sRefused st })
          descend
    lift :: MExpr -> String -> L MExpr
    lift body key =
      do  st <- get
          cid <- case Map.lookup key (sKeys st) of
                   Just c -> return c
                   Nothing ->
                     do  let c = CloneId (sNext st)
                             v = MDef { mdClone = c, mdName = mdName owner ++ "$lift", mdKey = Key [], mdKind = Value, mdParams = []
                                      , mdResult = mRep e, mdBody = Just body, mdInit = Nothing, mdNeeds = [], mdLifted = Nothing
                                      , mdVars = [], mdOwn = [], mdTwin = Nothing, mdCapsOwned = False, mdToken = Nothing, mdResType = Nothing }
                         put st { sNext = sNext st + 1, sKeys = Map.insert key c (sKeys st), sNew = v : sNew st
                                , sNewIds = Map.insert c (mRep e) (sNewIds st) }
                         return c
          modify' (\s -> s { sLog = ("lift " ++ mdName owner ++ ": " ++ describe e ++ " -> c" ++ (let CloneId n = cid in show n)) : sLog s })
          return e { mNode = MGlobal cid }
    descend :: L MExpr
    descend =
      case (mNode e, aKids a) of
        (MLetVal n v _, [va, ba]) ->
          do  v' <- rw fx owner env va
              newIds <- gets sNewIds
              let alias = case mNode v' of
                            MGlobal g | Just c <- Map.lookup g newIds, c == mRep v' -> Just (g, c)
                                      | Just gd <- Map.lookup g (fById fx), mdKind gd == Value, mdResult gd == mRep v' -> Just (g, mRep v')
                            _ -> Nothing
                  liftedHere = case (mNode v, alias) of { (MGlobal _, _) -> False; (_, Just _) -> True; _ -> False }
              b' <- rw fx owner (maybe (Map.delete n env) (\x -> Map.insert n x env) alias) ba
              -- a let of a value lifted here goes when nothing uses its variable any more (also no lifted function)
              if liftedHere && not (Map.member n (freeVars (fCaps fx) b'))
                then return b'
                else return e { mNode = MLetVal n v' b' }
        (MCase _ bs, sa : bas) ->
          do  s' <- rw fx owner env sa
              bs' <- forM (zip bs bas) (\((p, _), ba) -> (,) p <$> rw fx owner (foldr Map.delete env (patVars p)) ba)
              return e { mNode = MCase s' bs' }
        (MLam ps _, [ba]) ->
          do  b' <- rw fx owner (foldr (Map.delete . fst) env ps) ba
              return e { mNode = MLam ps b' }
        _ ->
          do  kids <- mapM (rw fx owner env) (aKids a)
              return (setChildren e kids)


-- the let variables of `env` used in the expression become their globals (a binder of the same name inside hides one)
substAliases :: Map.Map String (CloneId, Class) -> MExpr -> MExpr
substAliases env0 = go env0
  where
    go env e
      | Map.null env = e
      | otherwise =
          case mNode e of
            MLocal n | Just (g, _) <- Map.lookup n env -> e { mNode = MGlobal g }
            MLetVal n v b -> e { mNode = MLetVal n (go env v) (go (Map.delete n env) b) }
            MCase s bs -> e { mNode = MCase (go env s) [ (p, go (foldr Map.delete env (patVars p)) b) | (p, b) <- bs ] }
            MLam ps b -> e { mNode = MLam ps (go (foldr (Map.delete . fst) env ps) b) }
            _ -> runIdentity (mapChildren (Identity . go env) e)


-- a short text for the report
describe :: MExpr -> String
describe e =
  case mNode e of
    MCall h as -> "call of " ++ headText h ++ " (" ++ show (length as) ++ ")"
    MList xs -> "list of " ++ show (length xs)
    MLetVal _ _ b -> "let .. in " ++ describe b
    MTuple _ -> "tuple"
    MRecord _ -> "record"
    MCase _ _ -> "case"
    MIf _ _ -> "if"
    MGlobal (CloneId n) -> "c" ++ show n
    MLocal n -> n
    MKernel k _ -> k
    MAccess _ n _ -> "." ++ n
    MUpdate _ _ -> "record update"
    MSeq _ _ -> "sequence"
    _ -> "expression"
  where
    headText h = case mNode h of
      MGlobal (CloneId n) -> "c" ++ show n
      MKernel k _ -> k
      MCtor n _ _ -> n
      _ -> "?"


-- CANONICAL TEXT: binders renamed in order, so that equal expressions of Known's copies (names with "@k<n>") are one value

canon :: MExpr -> String
canon e0 = show (fst (runState (go Map.empty e0) (0 :: Int)))
  where
    fresh = do { k <- get; put (k + 1); return ("b" ++ show k) }
    go m e =
      case mNode e of
        MLocal n -> return e { mNode = MLocal (Map.findWithDefault n n m) }
        MLetVal n v b ->
          do  v' <- go m v
              n' <- fresh
              b' <- go (Map.insert n n' m) b
              return e { mNode = MLetVal n' v' b' }
        MCase s bs ->
          do  s' <- go m s
              bs' <- forM bs $ \(p, b) ->
                do  names <- forM (patVars p) (\v -> (,) v <$> fresh)
                    let m' = Map.union (Map.fromList names) m
                    b' <- go m' b
                    return (renamePat m' p, b')
              return e { mNode = MCase s' bs' }
        MLam ps b ->
          do  names <- forM ps (\(v, _) -> (,) v <$> fresh)
              let m' = Map.union (Map.fromList names) m
              b' <- go m' b
              return e { mNode = MLam [ (m' Map.! v, c) | (v, c) <- ps ] b' }
        _ -> mapChildren (go m) e
    renamePat m (MPat c n) =
      MPat c $ case n of
        PVar v -> PVar (Map.findWithDefault v v m)
        PCtor a t ps -> PCtor a t (map (renamePat m) ps)
        PRecord fs -> PRecord [ (i, Map.findWithDefault v v m, fc) | (i, v, fc) <- fs ]
        PTuple ps -> PTuple (map (renamePat m) ps)
        PCons a b -> PCons (renamePat m a) (renamePat m b)
        PAlias p v -> PAlias (renamePat m p) (Map.findWithDefault v v m)
        other -> other


-- RULE F VALUES: equal ones become one (the first); they read no value, so any of them may stand for the others

shareFloats :: Set.Set CloneId -> MProgram -> (MProgram, Int)
shareFloats fl prog
  | Map.null rename = (prog, 0)
  | otherwise = (prog { mpClones = [ re d | d <- mpClones prog, not (Map.member (mdClone d) rename) ] }, Map.size rename)
  where
    floats = [ (canon b, mdClone d) | d <- mpClones prog, mdName d == floatName, Just b <- [mdBody d], not (hasFloat fl b) ]
    firsts = Map.fromListWith (\_ old -> old) floats
    rename = Map.fromList [ (c, f) | (k, c) <- floats, let f = firsts Map.! k, f /= c ]
    to c = Map.findWithDefault c c rename
    re d = d { mdBody = fmap (renameRefs to) (mdBody d), mdNeeds = map to (mdNeeds d) }


renameRefs :: (CloneId -> CloneId) -> MExpr -> MExpr
renameRefs to e =
  case mNode e of
    MGlobal c -> e { mNode = MGlobal (to c) }
    _ -> runIdentity (mapChildren (Identity . renameRefs to) e)


-- THE ORDER OF INITIALISATION

-- the values read when an expression is evaluated: value reads, and the bodies of the builders it calls (their closures do not run)
evalReads :: Map.Map CloneId MDef -> Map.Map CloneId Int -> MExpr -> Set.Set CloneId
evalReads byId builders = go
  where
    go e =
      case mNode e of
        MGlobal c | Just d <- Map.lookup c byId, mdKind d == Value -> Set.singleton c
        MCall h as
          | MGlobal f <- mNode h, Map.member f builders, Just d <- Map.lookup f byId, Just b <- mdBody d ->
              Set.unions (go b : map go as)
        _ -> Set.unions (map go (children e))


-- the lifted values put in place: each right after the last value its evaluation reads (lifted ones first, in their own order)
placeAll :: [MDef] -> [MDef] -> Map.Map CloneId Int -> [MDef]
placeAll clones news builders = placeAfter readsOf clones ordered
  where
    byId = Map.fromList [ (mdClone d, d) | d <- clones ++ news ]
    newSet = Set.fromList (map mdClone news)
    readsOf d = maybe Set.empty (evalReads byId builders) (mdBody d)
    ordered = [ d | Graph.AcyclicSCC d <- Graph.stronglyConnComp [ (d, mdClone d, Set.toList (Set.intersection newSet (readsOf d))) | d <- news ] ]


-- | the lifted values that cannot be placed: a value that may reach one (through any reference) comes before the last value it reads.
-- Positions are those of the original clones; a lifted value sits right after its anchor (the last original value its evaluation
-- reads, through lifted ones). A cycle among lifted values makes them all late.
orderCheck :: MProgram -> [MDef] -> [MDef] -> Map.Map CloneId Int -> [CloneId]
orderCheck prog clones news builders =
  [ mdClone d | d <- news, let a = anchor (mdClone d), a >= Map.findWithDefault maxBound (mdClone d) earliest ] ++ cyclic
  where
    byId = Map.fromList [ (mdClone d, d) | d <- clones ++ news ]
    newSet = Set.fromList (map mdClone news)
    pos = Map.fromList (zip (map mdClone clones) [0 :: Int ..])
    readsOf c = maybe Set.empty (evalReads byId builders) (Map.lookup c byId >>= mdBody)
    anchorMemo = Map.fromList [ (mdClone d, anchorOf Set.empty (mdClone d)) | d <- news ]
    anchor c = Map.findWithDefault (-1) c anchorMemo
    anchorOf seen c =
      maximum ((-1) : [ if Set.member r newSet then (if Set.member r seen then maxBound else anchorOf (Set.insert c seen) r) else Map.findWithDefault (-1) r pos
                      | r <- Set.toList (readsOf c) ])
    cyclic = [ mdClone d | Graph.CyclicSCC ds <- Graph.stronglyConnComp [ (d, mdClone d, Set.toList (Set.intersection newSet (readsOf (mdClone d)))) | d <- news ], d <- ds ]
    -- earliest: for each clone, the least position of an original value that may reach it (its initialisation may use it)
    refs d = maybe [] exprRefs (mdBody d) ++ mdNeeds d
    isOrigValue d = mdKind d == Value && not (Set.member (mdClone d) newSet)
    firstValue = minimum (maxBound : [ i | d <- clones, isOrigValue d, Just i <- [Map.lookup (mdClone d) pos] ])
    seeds = Map.fromListWith min ([ (m, firstValue) | m <- Map.elems (mpMembers prog) ]
                                  ++ [ (r, i) | d <- clones, isOrigValue d, let i = pos Map.! mdClone d, r <- refs d ])
    sccs = reverse (Graph.stronglyConnComp [ (d, mdClone d, refs d) | d <- clones ++ news ])
    earliest = foldl visit seeds sccs
    visit m scc =
      let ds = Graph.flattenSCC scc
          cyc = case scc of { Graph.CyclicSCC _ -> True; _ -> False }
          inM = minimum (maxBound : mapMaybe (\d -> Map.lookup (mdClone d) m) ds)
          own = if cyc then minimum (maxBound : [ pos Map.! mdClone d | d <- ds, isOrigValue d ]) else maxBound
          here = min inM own
          m1 = if here == maxBound then m else foldl (\acc d -> Map.insertWith min (mdClone d) here acc) m ds
          out d = if isOrigValue d then min here (pos Map.! mdClone d) else here
      in foldl (\acc d -> let o = out d in if o == maxBound then acc else foldl (\a r -> Map.insertWith min r o a) acc (refs d)) m1 ds


-- HELPERS

-- | the expression with new children, in the order of `children`
setChildren :: MExpr -> [MExpr] -> MExpr
setChildren e ks =
  e { mNode =
        case (mNode e, ks) of
          (MCall _ as, h : as') | length as' == length as -> MCall h as'
          (MLam ps _, [b]) -> MLam ps b
          (MIf bs _, xs) | length xs == 2 * length bs + 1 -> MIf (pairs (take (2 * length bs) xs)) (last xs)
          (MLetVal n _ _, [v, b]) -> MLetVal n v b
          (MSeq _ _, [x, y]) -> MSeq x y
          (MCase _ bs, s : bs') | length bs' == length bs -> MCase s (zip (map fst bs) bs')
          (MAccess _ n i, [x]) -> MAccess x n i
          (MUpdate _ fs, x : vs) | length vs == length fs -> MUpdate x (zip (map fst fs) vs)
          (MRecord fs, vs) | length vs == length fs -> MRecord (zip (map fst fs) vs)
          (MTuple _, xs) -> MTuple xs
          (MList _, xs) -> MList xs
          (MDup vs _, [x]) -> MDup vs x
          (MDrop vs _, [x]) -> MDrop vs x
          (MOwn _, [x]) -> MOwn x
          (MUnpack s c ps _, [x]) -> MUnpack s c ps x
          (MSpec s cs ps t _, [x]) -> MSpec s cs ps t x
          (MReuse t kept _, [x]) -> MReuse t kept x
          (MFreeTok t _, [x]) -> MFreeTok t x
          (other, _) -> other }
  where
    pairs (c : b : rest) = (c, b) : pairs rest
    pairs _ = []


mapChildren :: Monad m => (MExpr -> m MExpr) -> MExpr -> m MExpr
mapChildren f e =
  do  node <- case mNode e of
        MCall h as -> MCall <$> f h <*> mapM f as
        MLam ps b -> MLam ps <$> f b
        MIf bs el -> MIf <$> mapM (\(c, b) -> (,) <$> f c <*> f b) bs <*> f el
        MLetVal n v b -> MLetVal n <$> f v <*> f b
        MSeq a b -> MSeq <$> f a <*> f b
        MCase s bs -> MCase <$> f s <*> mapM (\(p, b) -> (,) p <$> f b) bs
        MAccess x n i -> (\x' -> MAccess x' n i) <$> f x
        MUpdate x fs -> MUpdate <$> f x <*> mapM (\(n, v) -> (,) n <$> f v) fs
        MRecord fs -> MRecord <$> mapM (\(n, v) -> (,) n <$> f v) fs
        MTuple xs -> MTuple <$> mapM f xs
        MList xs -> MList <$> mapM f xs
        MDup vs x -> MDup vs <$> f x
        MDrop vs x -> MDrop vs <$> f x
        MUnpack a c ps x -> MUnpack a c ps <$> f x
        MSpec a cs ps t x -> MSpec a cs ps t <$> f x
        MReuse t kept x -> MReuse t kept <$> f x
        MFreeTok t x -> MFreeTok t <$> f x
        MOwn x -> MOwn <$> f x
        other -> return other
      return e { mNode = node }
