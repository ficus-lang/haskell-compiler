{-# LANGUAGE LambdaCase #-}
-- | R28: an argument or a `let` that Haskell computes only where it is used. After the translation, over all modules at once.
--
-- What is delayed: an argument for a parameter that some paths do not use, and a `let` that some paths do not use (T5.Lazy finds both),
-- when (a) it may crash or calls itself again, or (b) its work can grow with the input. Constructors, fields, arithmetic and single
-- lookups stay strict. What needs a delayed value to be computed is delayed too, or the value would be computed for it.
--
-- How: a parameter of type `a` becomes `() -> a` and its callers pass `\_ -> argument`, when no path can use it twice: it is computed
-- where every path from there on uses it, or at its one use. Otherwise it becomes `Lazy a` (the overlay's cell: computed at most once).
-- The same for a `let`. A function that is passed as a value, or with too few arguments, is wrapped in one with its old type.
--
-- What stays strict though it would qualify: the accumulator of a loop, `go (n - 1) (f acc)` in tail position: each round would add a
-- function around the last one, and the first use would need a stack as deep as the loop was long. GHC has such a stack. Only a value
-- that may crash is delayed there too.
module T5.Delay (Unit(..), Verdict(..), delayed) where

import Control.Monad.State.Strict (State, evalState, get, put)
import Data.Graph (SCC(..), stronglyConnComp)
import Data.List (isSuffixOf)
import qualified Data.Map.Strict as Map
import Data.Maybe (fromMaybe, isJust)
import qualified Data.Set as Set

import T5.Fmn
import T5.Held
import T5.Lazy


-- | A module under its Firmiana name; `unHand`: its Firmiana text is written by hand, so its functions keep their types. The line of each
-- declaration.
data Unit = Unit { unName :: String, unHand :: Bool, unTops :: [(Int, Top)] }


data Verdict = AsFunction | AsLazy | Strict String
  deriving (Eq, Ord)

instance Show Verdict where
  show = \case { AsFunction -> "() -> a"; AsLazy -> "Lazy a"; Strict why -> "strict: " ++ why }


data Form = Function | Cell
  deriving (Eq, Ord, Show)


-- | The Firmiana name of a module.
type Mod = String


-- | `pinned`: functions that Firmiana written by hand calls.
delayed :: Set.Set (String, String) -> Map.Map (String, String) Typ -> [Unit] -> ([[Top]], [(Place, Verdict)], [Held])
delayed pinned aliases units = (zipWith rewritten units results, [ (p, if light p then Strict "used only inside a function" else verdict p) | p <- everywhere, isJust (plCost p) ], heldValues analysed fns)
  where
    results = [ [ rewriteTop info (unName u) t | (_, t) <- unTops u ] | u <- units ]
    rewritten _ ts = map fst ts
    forms = Map.unions (concatMap (map snd) results)

    -- only what is translated counts; what is written by hand is neither looked at nor changed
    fns = [ Fn (unName u) n t ps b l | u <- units, not (unHand u), (l, TopFun n t ps b) <- unTops u ]
    analysed = analysis aliases fns
    everywhere = anPlaces analysed
    found = filter (not . light) everywhere
    light p = plInside p && maybe True ((== "work") . coClass) (plCost p)

    -- WHICH

    targets = Map.fromListWith (++) [ (plTarget p, [p]) | p <- found ]
    qualifies p = maybe False (\c -> coClass c /= "work" || coGrows c) (plCost p)
    -- with what a value that may crash goes into
    unsafe t = Set.member t unsafes
    unsafes = carry (Set.fromList [ t | (t, ps) <- Map.toList targets, any (maybe False ((/= "work") . coClass) . plCost) ps ])
    carry ts = let ts' = Set.union ts (takers ts) in if Set.size ts' == Set.size ts then ts else carry ts'
    impossible = Set.fromList [ t | t <- Map.keys targets, isJust (fixedReason t) ]
    fixedReason = \case
      Fold -> Just "foldr"
      Param k i
        | Set.member k chains -> Just "the chain function of a monad"
        | Set.notMember k defined -> Just "not found"
        | G m n <- k, Set.member (m, n) pinned -> Just "called by Firmiana written by hand"
        | Just t <- Map.lookup k signatures, length (fst (arrows t)) <= i -> Just "its type is behind a synonym"
      _ -> Nothing
    defined = Set.fromList ([ G (fnModule f) (fnName f) | f <- fns ] ++ [ L (fnModule f) (locId l) | f <- fns, Let ds _ <- universe (fnBody f), Fun l _ _ _ <- ds ])
    signatures = Map.fromList ([ (G (fnModule f) (fnName f), t) | f <- fns, Just t <- [fnType f] ]
      ++ [ (L (fnModule f) (locId l), t) | f <- fns, Let ds _ <- universe (fnBody f), Fun l (Just t) _ _ <- ds ])
    chains = Set.fromList [ k | f <- fns, Bind c _ _ _ <- universe (fnBody f), Just k <- [keyOf (fnModule f) (fst (unApp c))] ]

    chosen = settle impossible
    settle no =
      let d = spread no (Set.fromList [ t | (t, ps) <- Map.toList targets, Set.notMember t no, any qualifies ps ])
          loops = accumulators d
      in if Set.null loops then d else settle (Set.union no loops)
    accumulating = settled Set.empty impossible
    settled acc no =
      let d = spread no (Set.fromList [ t | (t, ps) <- Map.toList targets, Set.notMember t no, any qualifies ps ])
          loops = accumulators d
      in if Set.null loops then acc else settled (Set.union acc loops) (Set.union no loops)

    -- what would compute a delayed value is delayed too
    spread no d =
      let d' = Set.union d (Set.difference (takers d) no)
      in if Set.size d' == Set.size d then d else spread no d'
    -- the places that compute one of these values
    takers d =
      let held = variables d
      in Set.fromList [ t | (t, ps) <- Map.toList targets, p <- ps, not (Set.null (Set.map ((,) (plModule p)) (eagerLocals (plExp p)) `Set.intersection` held)) ]
    variables d = Set.fromList (concat [ case t of { Param k i -> [ (moduleOf k, v) | Just v <- [variableOf k i] ]; Value m _ vs -> [ (m, v) | v <- Set.toList vs ]; Fold -> [] } | t <- Set.toList d ])
    moduleOf = \case { G m _ -> m; L m _ -> m }
    variableOf k i = Map.lookup k parameters >>= \ps -> case drop i ps of { PVar v : _ -> Just (locId v); _ -> Nothing }
    parameters = Map.fromList ([ (G (fnModule f) (fnName f), fst (function (fnParams f) (fnBody f))) | f <- fns ]
      ++ [ (L (fnModule f) (locId l), fst (function ps b)) | f <- fns, Let ds _ <- universe (fnBody f), Fun l _ ps b <- ds ])

    -- LOOPS: a parameter that a tail call gives a value made from itself, over any number of functions
    accumulators d = Set.fromList
      [ t | CyclicSCC ts <- stronglyConnComp [ (t, t, map fst (Map.findWithDefault [] t edges)) | t <- Set.toList d ]
          , or [ to `elem` ts && changed | from <- ts, (to, changed) <- Map.findWithDefault [] from edges ], not (any unsafe ts), t <- ts ]
      where
        owner = Map.fromList [ ((moduleOf k, v), Param k i) | Param k i <- Set.toList d, Just v <- [variableOf k i] ]
        edges = Map.fromListWith (++)
          [ (from, [(to, a /= Local v)])
          | (m, b) <- bodies, call <- tails b, (h, as) <- [unApp call], Just k <- [keyOf m h], (i, a) <- zip [0 ..] as, let to = Param k i, Set.member to d
          , v <- Set.toList (through m Set.empty (Set.toList (locals a))), Just from <- [Map.lookup (m, locId v) owner] ]
    bodies = [ (fnModule f, snd (function (fnParams f) (fnBody f))) | f <- fns ] ++ [ (fnModule f, snd (function ps b)) | f <- fns, Let ds _ <- universe (fnBody f), Fun _ _ ps b <- ds ]
    tails = \case
      If _ a b -> tails a ++ tails b
      Case _ as -> concatMap (tails . snd) as
      Let _ b -> tails b
      Bind _ _ _ b -> tails b
      Lam _ b -> tails b
      e -> [e]
    -- the variables that a variable is made from, through local values
    through m seen = \case
      [] -> seen
      v : vs | Set.member v seen -> through m seen vs
             | otherwise -> through m (Set.insert v seen) (maybe [] Set.toList (Map.lookup (m, locId v) madeFrom) ++ vs)
    madeFrom = Map.fromList [ ((fnModule f, locId v), locals (decBody x)) | f <- fns, Let ds _ <- universe (fnBody f), x <- ds, isValue x, v <- decVars x ]
    isValue = \case { Fun _ _ (_ : _) _ -> False; Fun _ _ [] (Lam _ _) -> False; _ -> True }

    info = Info
      { inParams = Map.fromListWith Set.union [ (k, Set.singleton i) | Param k i <- Set.toList chosen ]
      , inValues = Set.fromList [ (m, v) | Value m v _ <- Set.toList chosen ]
      , inForms = forms
      , inArity = Map.map length parameters
      }

    verdict p = case plTarget p of
      t | Just f <- Map.lookup t forms -> case f of { Function -> AsFunction; Cell -> AsLazy }
        | Set.member t chosen -> Strict "something strict needs it"
        | Just why <- fixedReason t -> Strict why
        | Set.member t accumulating -> Strict "accumulator of a loop"
        | otherwise -> Strict "constant work"


data Info = Info
  { inParams :: Map.Map Key (Set.Set Int)
  , inValues :: Set.Set (Mod, Int)
  , inForms :: Map.Map Target Form          -- ^ the result of the rewriting itself, read only for the last step (what a call passes)
  , inArity :: Map.Map Key Int
  }



-- REWRITING


-- | A counter for new names, and the form that each delayed value got.
type R = State (Int, Map.Map Target Form)


rewriteTop :: Info -> Mod -> Top -> (Top, Map.Map Target Form)
rewriteTop info m top = case top of
  TopFun n t ps b ->
    let (fs, (ps', b')) = run (functionOf info m (G m n) ps b) in (TopFun n (retype fs (G m n) t) ps' (resolved info b'), fs)
  TopType n vs cs ds ms ->
    let rs = [ (Member k t ps (resolved info b'), fs) | Member k t ps b <- ms, let (fs, b') = run (expression info m b) ] in (TopType n vs cs ds (map fst rs), Map.unions (map snd rs))
  _ -> (top, Map.empty)
  where
    run act = evalState (do { x <- act; (_, fs) <- get; pure (fs, x) }) (0, Map.empty)
    retype fs k = fmap (typeWith (Map.fromList [ (i, f) | (Param k' i, f) <- Map.toList fs, k' == k ]))


typeWith :: Map.Map Int Form -> Typ -> Typ
typeWith forms = go 0
  where
    go i = \case
      TFun a b -> TFun (case Map.lookup i forms of { Just Function -> TFun (TTup []) a; Just Cell -> TCon (Ref "Lazy" (Just "Lazy") "Lazy") [a]; Nothing -> a }) (go (i + 1 :: Int) b)
      t -> t


fresh :: String -> R Loc
fresh base = do
  (n, fs) <- get
  put (n + 1, fs)
  pure (Loc (negate (9000000000000 + n)) base)


record :: Target -> Form -> R ()
record t f = do
  (n, fs) <- get
  put (n, Map.insert t f fs)


-- | Parameters and body of a function, with the calls in it, the local values and its own delayed parameters.
functionOf :: Info -> Mod -> Key -> [Pat] -> Exp -> R ([Pat], Exp)
functionOf info m k ps b = do
  let (groups, inner) = lambdas b
      mine = Map.findWithDefault Set.empty k (inParams info)
  inner' <- expression info m inner
  let flat = ps ++ concat groups
      step (qs, e) (i, p)
        | Set.member i mine = case p of
            PVar v -> do
              (form, v', e') <- place (partial info m) v (\force -> Fun v Nothing [] force) (Set.singleton (locId v)) e
              record (Param k i) form
              pure (qs ++ [PVar v'], e')
            _ -> record (Param k i) Function >> pure (qs ++ [p], e)
        | otherwise = pure (qs ++ [p], e)
  (flat', body) <- foldlM' step ([], inner') (zip [0 ..] flat)
  let (ps', more) = splitAt (length ps) flat'
      regroup qs = \case { [] -> body; g : gs -> let (a, r) = splitAt (length g) qs in Lam a (regroup r gs) }
  pure (ps', regroup more groups)
  where
    lambdas = \case { Lam qs e -> let (gs, e') = lambdas e in (qs : gs, e'); e -> ([], e) }
    foldlM' f z = \case { [] -> pure z; x : xs -> f z x >>= \z' -> foldlM' f z' xs }


-- | Calls of functions with delayed parameters, and delayed local values, from the inside out.
expression :: Info -> Mod -> Exp -> R Exp
expression info m = go
  where
    go e = case e of
      Let ds b -> do
        ds' <- mapM dec ds
        b' <- go b
        locals' Set.empty ds' b'
      _ | (h, as) <- unApp e, Just k <- keyOf m h, Just is <- Map.lookup k (inParams info) -> do
            as' <- mapM go as
            call k h (Set.toAscList is) as'
      App f as -> App <$> go f <*> mapM go as
      Bin o a b -> Bin o <$> go a <*> go b
      Neg a -> Neg <$> go a
      Lam ps b -> Lam ps <$> go b
      If c a b -> If <$> go c <*> go a <*> go b
      Case s as -> Case <$> go s <*> mapM (\(p, b) -> (,) p <$> go b) as
      Tup as -> Tup <$> mapM go as
      Lst as -> Lst <$> mapM go as
      Rec fs -> Rec <$> mapM (\(n, x) -> (,) n <$> go x) fs
      Upd r fs -> Upd <$> go r <*> mapM (\(n, x) -> (,) n <$> go x) fs
      Get r n -> (`Get` n) <$> go r
      Bind c a p b -> Bind <$> go c <*> go a <*> pure p <*> go b
      _ -> pure e

    dec = \case
      Fun l t ps b | not (null ps) || isLam b -> do
                       (ps', b') <- functionOf info m (L m (locId l)) ps b
                       (_, fs) <- get
                       pure (Fun l (fmap (typeWith (Map.fromList [ (i, f) | (Param k i, f) <- Map.toList fs, k == L m (locId l) ])) t) ps' b')
                   | otherwise -> Fun l t ps <$> go b
      Destr p b -> Destr p <$> go b
    isLam = \case { Lam _ _ -> True; _ -> False }

    -- one delayed value after the other. `done`: those that are seen to
    locals' done ds b = case [ (d, v) | d <- ds, v : _ <- [decVars d], Set.member (m, locId v) (inValues info), Set.notMember v done, isValue d ] of
      (d, v) : _
        -- the rewriting has left every path with a use
        | certain ids scope -> locals' (Set.insert v done) ds b
        | otherwise -> do
            (form, v', e) <- place (partial info m) v redo ids scope
            record (Value m (locId v) ids) form
            let made = case form of
                  Function -> Fun v' Nothing [PTup []] (decBody d)
                  Cell -> Fun v' Nothing [] (App (lazy "makeLazy") [Lam [PWild] (decBody d)])
            case e of
              Let rest b' | not (null others) -> locals' (Set.insert v done) (made : rest) b'
              _ -> pure (Let [made] e)
        where
          others = [ x | x <- ds, take 1 (decVars x) /= [v] ]
          scope = if null others then b else Let others b
          ids = Set.fromList (map locId (decVars d))
          redo force = case d of { Fun l t _ _ -> Fun l t [] force; Destr p _ -> Destr p force }
      [] -> pure (Let ds b)
    isValue = \case { Fun _ _ (_ : _) _ -> False; Fun _ _ [] (Lam _ _) -> False; _ -> True }

    call k h is as
      | last is < length as = pure (App h (mark 0 as))
      -- too few arguments: a function with the old type. What has work is computed once, before
      | otherwise = do
          (lets, as') <- unzip <$> mapM (held is) (zip [0 ..] as)
          xs <- mapM (const (fresh "arg")) [length as .. last is]
          let e = Lam (map PVar xs) (App h (mark 0 (as' ++ map Local xs)))
          pure (case concat lets of { [] -> e; ds -> Let ds e })
      where
        mark i = \case
          [] -> []
          x : xs | i `elem` is -> later k i x : mark (i + 1) xs
                 | otherwise -> x : mark (i + 1) xs
    held is (i, a)
      | harmless a = pure ([], a)
      | i `elem` is = do { x <- fresh "lazyArg"; pure ([Fun x Nothing [] (App (lazy "makeLazy") [Lam [PWild] a])], App (lazy "lazyValue") [Local x]) }
      | otherwise = do { x <- fresh "arg"; pure ([Fun x Nothing [] a], Local x) }


lazy :: String -> Exp
lazy n = Var (Ref "Lazy" (Just "Lazy") n)


-- | An argument for a delayed parameter, while its form is not known.
later :: Key -> Int -> Exp -> Exp
later k i a = App (Var (Ref "$later" (Just (encode k)) (show i))) [a]
  where encode = \case { G m n -> "G " ++ m ++ " " ++ n; L m u -> "L " ++ m ++ " " ++ show u }

isLater :: Exp -> Maybe (Target, Exp)
isLater = \case
  App (Var (Ref "$later" (Just k) i)) [a] -> Just (Param (case words k of { ["G", m, n] -> G m n; ["L", m, u] -> L m (read u); _ -> G "" "" }) (read i), a)
  _ -> Nothing


-- | The last step: what the call passes, by the form of the parameter. A value that is delayed itself is passed on as it is.
resolved :: Info -> Exp -> Exp
resolved info = go
  where
    go e = case isLater e of
      Just (t, a) -> case (fromMaybe Function (Map.lookup t (inForms info)), go a) of
        (Function, App f@(Local _) [Tup []]) -> f
        (Function, x) -> Lam [PWild] x
        (Cell, App (Var (Ref "Lazy" _ "lazyValue")) [x@(Local _)]) -> x
        (Cell, App f@(Local _) [Tup []]) -> App (lazy "makeLazy") [f]
        (Cell, x) -> App (lazy "makeLazy") [Lam [PWild] x]
      Nothing -> mapE go e


-- | A partial application that holds a delayed argument: its arguments. The function it makes may be called any number of
-- times (`mapM (f env) xs`), and a `() -> a` would be computed at each; Haskell computes it once, so it has to be a cell.
partial :: Info -> Mod -> Exp -> [Exp]
partial info m x = case unApp x of
  (h, as) | Just k <- keyOf m h, Just n <- Map.lookup k (inArity info), length as < n -> [ a | Just (_, a) <- map isLater as ]
  _ -> []


-- | Does every path compute one of these variables? Not inside a lambda, and not for an argument that is delayed itself.
certain :: Set.Set Int -> Exp -> Bool
certain ids = go
  where
    go x = case x of
      Local l -> Set.member (locId l) ids
      _ | isJust (isLater x) -> False
      Lam _ _ -> False
      If c a b -> go c || (go a && go b)
      Case s as -> go s || (not (null as) && all (go . snd) as)
      Let ds b -> go b || or [ go (decBody d) | d <- ds, case d of { Fun _ _ (_ : _) _ -> False; Fun _ _ [] (Lam _ _) -> False; _ -> True } ]
      Bin o a _ | o `elem` ["&&", "||"] -> go a
      Bind c a _ _ -> go c || go a
      _ -> any go (children x)


-- | A function of `()` that this pass has made: called once at most.
delayedHere :: Loc -> Bool
delayedHere l = "Later" `isSuffixOf` locBase l


-- | Where a delayed value is computed: its form, its new name, and the expression with it. `bind force`: the declaration of its
-- variables by the forced value.
place :: (Exp -> [Exp]) -> Loc -> (Exp -> Dec) -> Set.Set Int -> Exp -> R (Form, Loc, Exp)
place shared v bind ids e = pure $ case go e of
  Just e' -> (Function, asFunction, e')
  Nothing -> (Cell, asCell, at (App (lazy "lazyValue") [Local asCell]) e)
  where
    asFunction = Loc (negate (abs (locId v)) - 6000000000000) (locBase v ++ "Later")
    asCell = Loc (negate (abs (locId v)) - 7500000000000) (locBase v ++ "Lazy")
    now = App (Local asFunction) [Tup []]

    -- at the uses themselves
    at force = \case
      x@(Local l) | Set.member (locId l) ids -> case bind force of { Fun {} -> force; d -> Let [d] x }
      -- a record update starts with a name
      x@(Upd (Local l) _) | Set.member (locId l) ids -> Let [bind force] x
      x -> mapE (at force) x

    uses x = not (Set.null (Set.map locId (locals x) `Set.intersection` ids))

    go x
      | not (uses x) = Just x
      | certain ids x = Just (case x of { Let ds b -> Let (bind now : ds) b; _ -> Let [bind now] x })
      | Just x' <- below x = Just x'
      | count x <= (1 :: Int) = Just (at now x)
      | otherwise = Nothing
    below = \case
      If c a b | not (uses c) -> If c <$> go a <*> go b
      Case s as | not (uses s) -> Case s <$> mapM (\(p, b) -> (,) p <$> go b) as
      Let ds b | not (any (uses . decBody) ds) -> Let ds <$> go b
               | not (uses b), [Fun l t [PTup []] x] <- filter (uses . decBody) ds ->
                   (\x' -> Let [ case d of { Fun k _ _ _ | k == l -> Fun l t [PTup []] x'; _ -> d } | d <- ds ] b) <$> go x
      Bin o a b | o `elem` ["&&", "||"], not (uses a) -> Bin o a <$> go b
      Bind c a p b | not (uses a), not (uses c) -> Bind c a p <$> go b
      _ -> Nothing

    -- how often can one path compute it? 2: more than once
    count x = min 2 $ case x of
      Local l | Set.member (locId l) ids -> 1
      _ | any uses (shared x) -> 2
      If c a b -> count c + max (count a) (count b)
      Case s as -> count s + maximum (0 : map (count . snd) as)
      Lam _ b -> many b
      Let ds b -> count b + sum [ case d of { Fun l _ [PTup []] y | delayedHere l -> count y; Fun _ _ (_ : _) y -> many y; _ -> count (decBody d) } | d <- ds ]
      Bind (Var r) a _ b | refHome r `elem` ["Maybe", "Result", "T5.Maybe", "T5.Either", "T5.Identity"] -> count a + count b
      Bind c a _ b -> count c + count a + many b
      _ -> sum (map count (children x))
    many x = if uses x then 2 else 0

