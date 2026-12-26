{-# OPTIONS_GHC -Wall #-}
{-# LANGUAGE PatternGuards #-}
module Firmiana.Mono.Keep
  ( keepOn
  , KeepCell
  , keepCell
  , cellOfVars
  , placeBest
  , keepProgram
  , headerKept
  )
  where


-- REUSE-2, slice 2c (docs/notes/REUSE-2.md, section 1, "Kept fields"): a constructor built in the cell of a reuse token does not write
-- what the cell holds already.
--
--     ins (Node Red l k v r) -> Node Red (ins l) k v r        -- keeps the colour, k, v, r and the header
--
-- What a token's cell holds is known from the pattern that matched it (`KeepCell`): at a field whose pattern is a variable, the value of
-- that variable; at one whose pattern is a literal or an enumeration constant, that constant; and the header of its constructor.
-- Field i of an application of the same field classes is KEPT when argument i is that variable or constant (`keepSet`).
--
--   * `placeBest` places a token: of the fitting applications that are evaluated on every path it takes the one that keeps most fields
--     (the first of those), else each tail arm is searched by itself, as `Firmiana.Mono.ReuseTree.placeOver` does;
--   * `keepProgram` writes the kept fields into the `MReuse` nodes, after the counts are in. The list has the positions of the fields and
--     `headerKept` when the constructor is the same one; it is empty when no field is kept, and then the C is that of before.
--
-- The counts do not change: a kept reference field had its count moved to the variable (`MSpec`), and the application moves it back. A
-- variable that is used again gets a second count first (`MDup`), which is the one the application stores.
--
-- Nothing writes a token's cell before its reuse, and a pattern variable is never assigned; a name that is bound again in between is another
-- variable (`forget`). Firmiana.Mono.KeepCheck verifies the lists on the final program. Off: `FIRMIANA_NO_REUSE_KEEP=1`.


import qualified Data.Map.Strict as Map
import Firmiana.DevBuild (production)
import Firmiana.Mono.Class
import Firmiana.Mono.Free (patBinders)
import Firmiana.Mono.Ir
import Firmiana.Mono.IterState (mapNode)
import Firmiana.Mono.Layout (objSizeClass)
import Firmiana.Mono.Reuse (Cell(..), appCell)
import System.Environment (lookupEnv)
import System.IO.Unsafe (unsafePerformIO)


keepOn :: () -> Bool
keepOn () =
  production () && keepOnEnv


{-# NOINLINE keepOnEnv #-}
keepOnEnv :: Bool
keepOnEnv = unsafePerformIO (do { a <- lookupEnv "FIRMIANA_NO_REUSE_KEEP"; b <- lookupEnv "FIRMIANA_NO_REUSE_TREES"; return (a /= Just "1" && b /= Just "1") })


-- | the entry of a keep list that stands for the header
headerKept :: Int
headerKept = -1


-- | what a field of a matched cell is known to hold
data Slot
  = Holds String               -- the value of this variable
  | HoldsLit MLit
  | HoldsEnum Int
  | Unknown


data KeepCell =
  KeepCell
    { kcTag :: Maybe Int       -- the constructor, when it is known
    , kcFields :: [Class]
    , kcSlots :: [Slot]
    }


-- | what is known of the cell that a constructor or `::` pattern matched
keepCell :: MPat -> Maybe KeepCell
keepCell (MPat _ node) =
  case node of
    PCtor _ tag ps | not (null ps) -> Just (build tag (map (boxed . mpRep) ps) ps)
    PCons h t -> Just (build 1 [boxed (mpRep h), CRef] [h, t])
    PAlias q _ -> keepCell q
    _ -> Nothing
  where
    build tag fcs ps = KeepCell (Just tag) fcs (zipWith slot fcs ps)
    boxed c = case c of { CStruct _ -> CRef; _ -> c }
    slot fc q =
      if mpRep q /= fc then Unknown else
      case mpNode q of
        PVar v -> Holds v
        PLit l | fc /= CRef -> HoldsLit l
        PCtor _ tag [] | fc == CEnum -> HoldsEnum tag
        PAlias q1 _ -> slot fc q1
        _ -> Unknown


-- | the same for a cell of which only the variables are known (the late specialization)
cellOfVars :: Cell -> KeepCell
cellOfVars cell =
  KeepCell Nothing (cellFields cell) [ slot i fc | (i, fc) <- zip [0 ..] (cellFields cell) ]
  where
    slot i fc = case [ v | (j, v, c) <- cellVars cell, j == i, c == fc ] of { v : _ -> Holds v; [] -> Unknown }


-- the variable `n` is bound again: the cell does not hold the new one
forget :: String -> KeepCell -> KeepCell
forget n kc =
  kc { kcSlots = map (\s -> case s of { Holds v | v == n -> Unknown; _ -> s }) (kcSlots kc) }


-- | the fields that the application keeps when it is built in the cell
keepSet :: KeepCell -> MExpr -> [Int]
keepSet kc app =
  case mNode app of
    MCall h args | appCell app == Just (kcFields kc) ->
      let kept = [ i | (i, (fc, (s, a))) <- zip [0 ..] (zip (kcFields kc) (zip (kcSlots kc) args)), mRep a == fc, same s (counted a) ]
          tag = case mNode h of { MCtor _ t _ -> t; _ -> 1 }
      in if null kept then [] else if kcTag kc == Just tag then headerKept : kept else kept
    _ -> []
  where
    -- an argument that is a variable used again: it gets its count, then it is stored
    counted a = case mNode a of { MDup _ b -> counted b; _ -> a }
    same s a =
      case (s, mNode a) of
        (Holds v, MLocal n) -> v == n
        (HoldsLit l, MLit m) -> sameLit l m
        (HoldsEnum t, MCtor _ u _) -> t == u
        _ -> False
    -- no Float: 0.0 and -0.0 are equal, and not the same
    sameLit l m =
      case (l, m) of
        (LInt a, LInt b) -> a == b
        (LChar a, LChar b) -> a == b
        _ -> False


-- PLACEMENT


-- | `Firmiana.Mono.ReuseTree.placeOver` by kept fields: the body with the token (of size class `k`) used once on every path; `Nothing` when no
-- path has a fitting application without a token
placeBest :: String -> Int -> Maybe KeepCell -> MExpr -> Maybe MExpr
placeBest tok k cell0 = tails cell0
  where
    -- the whole of an expression in tail position
    tails :: Maybe KeepCell -> MExpr -> Maybe MExpr
    tails cell e =
      case best cell e of
        Just (_, e') -> Just e'
        Nothing -> arms cell e
    -- no application is evaluated on every path: the arms at the end of the expression
    arms cell e =
      let node = MExpr (mRep e) in
      case mNode e of
        MLetVal n v b -> node . MLetVal n v <$> arms (without n cell) b
        MSeq a b -> node . MSeq a <$> arms cell b
        MFreeTok t b -> node . MFreeTok t <$> arms cell b
        MCase s bs ->
          let done = [ (p, arm (foldr (without . fst) cell (patBinders p)) b) | (p, b) <- bs ]
          in if any (snd . snd) done then Just (node (MCase s [ (p, fst a) | (p, a) <- done ])) else Nothing
        MIf ((c, b) : rest) final ->
          let (b', usedB) = arm cell b
              (e', usedE) = arm cell (if null rest then final else node (MIf rest final))
          in if usedB || usedE then Just (node (MIf [(c, b')] e')) else Nothing
        _ -> Nothing
    arm cell b = case tails cell b of { Just b' -> (b', True); Nothing -> (MExpr (mRep b) (MFreeTok tok b), False) }
    -- the best of the fitting applications that are evaluated whenever the expression is: the number of fields it keeps, and the expression
    -- with the token there. The first one of the best, in the order of evaluation
    best :: Maybe KeepCell -> MExpr -> Maybe (Int, MExpr)
    best cell e =
      let node = MExpr (mRep e) in
      case mNode e of
        MCall h args
          | MKernel name _ <- mNode h, name `elem` ["elm/core:Basics.and", "elm/core:Basics.or"] ->
              case args of
                a : rest -> with (\a' -> node (MCall h (a' : rest))) (best cell a)
                [] -> Nothing
          | otherwise ->
              better (with (node . MCall h) (among cell args))
                     (if (appCell e >>= objSizeClass) == Just k then Just (score cell e, node (MReuse tok [] e)) else Nothing)
        MReuse t kept x ->
          case mNode x of
            MCall h args -> with (\args' -> node (MReuse t kept (MExpr (mRep x) (MCall h args')))) (among cell args)
            _ -> Nothing
        MLetVal n v b -> better (with (\v' -> node (MLetVal n v' b)) (best cell v)) (with (node . MLetVal n v) (best (without n cell) b))
        MSeq a b -> better (with (\a' -> node (MSeq a' b)) (best cell a)) (with (node . MSeq a) (best cell b))
        MRecord fs -> with (\xs -> node (MRecord (zip (map fst fs) xs))) (among cell (map snd fs))
        MTuple xs -> with (node . MTuple) (among cell xs)
        MList xs -> with (node . MList) (among cell xs)
        MAccess r f i -> with (\r' -> node (MAccess r' f i)) (best cell r)
        MIf ((c, b) : rest) final -> with (\c' -> node (MIf ((c', b) : rest) final)) (best cell c)
        MCase s bs -> with (\s' -> node (MCase s' bs)) (best cell s)
        MFreeTok t b -> with (node . MFreeTok t) (best cell b)
        _ -> Nothing
    among :: Maybe KeepCell -> [MExpr] -> Maybe (Int, [MExpr])
    among cell xs =
      case xs of
        [] -> Nothing
        x : rest -> betterList (fmap (\(n, x') -> (n, x' : rest)) (best cell x)) (fmap (\(n, rest') -> (n, x : rest')) (among cell rest))
    with :: (a -> MExpr) -> Maybe (Int, a) -> Maybe (Int, MExpr)
    with f r = fmap (\(n, x) -> (n, f x)) r
    better :: Maybe (Int, MExpr) -> Maybe (Int, MExpr) -> Maybe (Int, MExpr)
    better a b =
      case (a, b) of
        (Just (n, _), Just (m, _)) -> if m > n then b else a
        (Nothing, _) -> b
        _ -> a
    betterList :: Maybe (Int, [MExpr]) -> Maybe (Int, [MExpr]) -> Maybe (Int, [MExpr])
    betterList a b =
      case (a, b) of
        (Just (n, _), Just (m, _)) -> if m > n then b else a
        (Nothing, _) -> b
        _ -> a
    without n cell = fmap (forget n) cell
    score cell e = case cell of { Just kc -> length (filter (>= 0) (keepSet kc e)); Nothing -> 0 }


-- KEEP LISTS


-- A name that is bound gets the time of its binding; what a cell holds is known from the time of its match on, for the names that were
-- not bound later
data Env =
  Env
    { enNow :: Int
    , enBound :: Map.Map String Int
    , enCells :: Map.Map String (Int, KeepCell)    -- the matched variables, and the names of inner cells
    , enTokens :: Map.Map String (Int, KeepCell)
    }


-- | the counted program with the keep list of every `MReuse`
keepProgram :: MProgram -> MProgram
keepProgram program =
  if keepOn () then program { mpClones = map def (mpClones program) } else program
  where
    def d = case mdBody d of { Just b | hasReuse b -> d { mdBody = Just (go (Env 0 Map.empty Map.empty Map.empty) b) }; _ -> d }
    hasReuse e = case mNode e of { MReuse _ _ _ -> True; _ -> any hasReuse (children e) }
    go :: Env -> MExpr -> MExpr
    go env e =
      case mNode e of
        MReuse t _ x -> e { mNode = MReuse t (maybe [] (\(at, kc) -> keepSet (current env at kc) x) (Map.lookup t (enTokens env))) (go env x) }
        MLetVal n v b -> e { mNode = MLetVal n (go env v) (go (bind [n] env) b) }
        MCase s bs -> e { mNode = MCase (go env s) [ (p, go (matched s p (bind (map fst (patBinders p)) env)) b) | (p, b) <- bs ] }
        MSpec s fcs vs (Just t) b ->
          let tokens =
                case Map.lookup s (enCells env) of
                  Just (at, kc) | not (later env at s) -> Map.insert t (at, kc) (enTokens env)
                  _ -> Map.delete t (enTokens env)
          in e { mNode = MSpec s fcs vs (Just t) (go env { enTokens = tokens } b) }
        node -> e { mNode = mapNode (go env) node }
    bind ns env = env { enNow = enNow env + 1, enBound = foldr (\n m -> Map.insert n (enNow env + 1) m) (enBound env) ns }
    later env at n = Map.findWithDefault 0 n (enBound env) > at
    current env at kc = kc { kcSlots = map (\s -> case s of { Holds v | later env at v -> Unknown; _ -> s }) (kcSlots kc) }
    matched s p env =
      let root = case mNode s of { MLocal n | n `notElem` map fst (patBinders p) -> named n p; _ -> [] }
      in env { enCells = foldr (\(n, kc) m -> Map.insert n (enNow env, kc) m) (enCells env) (root ++ inner p) }
    named n p = maybe [] (\kc -> [(n, kc)]) (keepCell p)
    -- the named inner cells: `(pattern) as _ct<N>`
    inner (MPat _ node) =
      case node of
        PCtor _ _ ps -> concatMap inner ps
        PCons h t -> inner h ++ inner t
        PTuple ps -> concatMap inner ps
        PAlias q n -> named n q ++ inner q
        _ -> []
