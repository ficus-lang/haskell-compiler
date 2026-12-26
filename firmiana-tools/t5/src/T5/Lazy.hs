{-# LANGUAGE LambdaCase #-}
-- | What Haskell computes only when it is used and Firmiana always: an argument for a parameter that some paths do not use, a `let`
-- that some paths do not use, the rest of a `foldr` that its step does not use. Nothing is translated here: T5.Delay (R28) does that
-- with the places found. It reads the translation, so what R7 has moved into a branch and what a rule has wrapped in a lambda is not in it.
--
-- `must`: the locals that every path of an expression uses. A crash uses everything. A parameter counts as used where it is
-- passed on, except to a parameter of a project function that is not used on every path itself.
module T5.Lazy (Fn(..), Place(..), Target(..), Cost(..), Key(..), Analysis(..), analysis, Table, Uses(..), must, has, join, unApp, function, arrows, keyOf, eagerCalls, eagerLocals, monadModule) where

import Data.Graph (SCC(..), stronglyConnComp)
import qualified Data.IntSet as IS
import Data.List (intercalate, isInfixOf, isPrefixOf, sortOn)
import qualified Data.Map.Strict as Map
import Data.Maybe (fromMaybe, mapMaybe)
import qualified Data.Set as Set

import T5.Fmn
import T5.Print


-- | A top level function or value, with the Firmiana name of its module and its line.
data Fn = Fn { fnModule :: String, fnName :: String, fnType :: Maybe Typ, fnParams :: [Pat], fnBody :: Exp, fnLine :: Int }


-- | A parameter of a function that is not used on every path and what a call passes, or a local value that is not used on every path.
data Place = Place
  { plTarget :: Target
  , plCost :: Maybe Cost        -- ^ Nothing: no work, or none worth a lambda
  , plInside :: Bool            -- ^ every path uses it, but only in a function that may never run. Small work is not listed
  , plModule :: String
  , plLine :: Int
  , plFunction :: String
  , plWhere :: String
  , plExp :: Exp
  , plText :: String
  }

data Target = Param Key Int | Value String Int (Set.Set Int) | Fold
  deriving (Eq, Ord)

-- | `coGrows`: the work can grow with the input: a recursive or an unknown function, a fold, a map, a walk, of something that is
-- not the same in every run (it has a variable)
-- `coCause`: the function that may crash, the callee that calls one, or the function of the cycle
data Cost = Cost { coClass :: String, coScore :: Int, coGrows :: Bool, coCause :: String }


-- | A function: of a module, or local (GHC's unique in a module).
data Key = G String String | L String Int
  deriving (Eq, Ord, Show)


data Must = Every | These IS.IntSet

join, meet :: Must -> Must -> Must
join (These a) (These b) = These (IS.union a b)
join _ _ = Every
meet Every b = b
meet a Every = a
meet (These a) (These b) = These (IS.intersection a b)

joins :: [Must] -> Must
joins = foldr join (These IS.empty)

has :: Must -> Loc -> Bool
has m l = case m of { Every -> True; These s -> IS.member (locId l) s }


-- | for every function, which parameters every path uses
type Table = Map.Map Key [Bool]


-- | The head of an application and all its arguments.
unApp :: Exp -> (Exp, [Exp])
unApp = \case
  App f as -> let (g, bs) = unApp f in (g, bs ++ as)
  Bin "<|" f x -> let (g, bs) = unApp f in (g, bs ++ [x])
  -- only onto a call: `x |> f` with a local `f` stays an operator
  Bin "|>" x f | (g@(Var _), bs) <- unApp f -> (g, bs ++ [x])
  e -> (e, [])


keyOf :: String -> Exp -> Maybe Key
keyOf = key

key :: String -> Exp -> Maybe Key
key m = \case
  Local l -> Just (L m (locId l))
  Var r | not (isConName (refName r)) -> Just (G (if refHome r == "" then m else refHome r) (refName r))
  _ -> Nothing


-- | What counts as used: also what is used in a lambda; what is used at once; or the same without what only goes into a constructor, a
-- tuple, a list or a function that no one knows (T5.Held).
data Uses = InLambdas | AtOnce | NotHeld
  deriving Eq


must :: Uses -> Table -> String -> Exp -> Must
must uses table m = go
  where
    go e = case e of
      Local l -> These (IS.singleton (locId l))
      _ | uses == NotHeld, holds e -> case unApp e of { (Local l, _ : _) -> These (IS.singleton (locId l)); _ -> These IS.empty }
      App _ _ -> call
      Bin "<|" _ _ -> call
      Bin "|>" _ _ | (Var _, _) <- unApp e -> call
      Bin o a b | o `elem` ["&&", "||"] -> go a
                | otherwise -> join (go a) (go b)
      -- `a || b` was false: both were needed
      If c a b -> join (go c) (meet (join (go a) (sides "&&" c)) (join (go b) (sides "||" c)))
      Case (Tup es) as | Just rows <- mapM (columns (length es) . fst) as, not (null as) ->
        foldr1 meet [ joins (go b : [ go x | (j, x, p) <- zip3 [0 ..] es row, j `elem` forced || strict p || or [ go b `has` v | PVar v <- [p] ] ])
                    | (k, (row, (_, b))) <- zip [1 ..] (zip rows as)
                    , let forced = concat [ take 1 [ j | (j, p) <- zip [0 :: Int ..] r, strict p ] | r <- take k rows ] ]
      Case s as -> join (go s) (if null as then These IS.empty else foldr1 meet (map (go . snd) as))
      Let ds b -> close ds (go b)
      Lam _ b -> if uses == InLambdas then go b else These IS.empty
      _ -> joins (map go (children e))
      where
        call = case unApp e of
          (Var (Ref "T5.Crash" _ _), _) -> Every
          (f, as) | Just k <- key m f, Just flags <- Map.lookup k table -> joins (go f : [ go a | (a, u) <- zip as (flags ++ repeat True), u ])
                  | otherwise -> joins (map go (f : as))
    holds = \case
      Tup (_ : _) -> True
      Lst (_ : _) -> True
      Rec _ -> True
      Bin "::" _ _ -> True
      e -> case unApp e of
        (Var c, _ : _) -> isConName (refName c)
        (Local l, _ : _) -> Map.notMember (L m (locId l)) table
        _ -> False
    sides o = \case { Bin p a b | p == o -> join (sides o a) (sides o b); e -> go e }
    close ds s =
      let more = [ go (decBody d) | d <- ds, any (s `has`) (decVars d) ]
          s' = joins (s : more)
      in case (s, s') of
        (These a, These b) | IS.size a /= IS.size b -> close ds s'
        _ -> s'
    columns n = \case { PTup ps | length ps == n -> Just ps; PWild -> Just (replicate n PWild); _ -> Nothing }


strict :: Pat -> Bool
strict = \case { PVar _ -> False; PWild -> False; _ -> True }


-- | Parameters and body, through a lambda on the right.
function :: [Pat] -> Exp -> ([Pat], Exp)
function ps = \case { Lam qs b -> let (rs, b') = function (ps ++ qs) b in (rs, b'); b -> (ps, b) }


-- | `anCost`: of an expression in a module, inside these functions; `anHeld`: `must` with `NotHeld`; `anDefined`: every function with its
-- parameters and body.
data Analysis = Analysis
  { anPlaces :: [Place]
  , anCost :: String -> [Key] -> Exp -> Maybe Cost
  , anHeld :: Table
  , anDefined :: Map.Map Key ([Pat], Exp)
  , anCycle :: Key -> Maybe Int
  , anText :: Exp -> String
  }


analysis :: Map.Map (String, String) Typ -> [Fn] -> Analysis
analysis aliases fns = Analysis
  { anPlaces = sortOn (maybe 0 (negate . coScore) . plCost) (concatMap ofFn fns)
  , anCost = cost
  , anHeld = tableOf NotHeld
  , anDefined = Map.fromList [ (k, (ps, b)) | (k, _, ps, b) <- bodies ]
  , anCycle = (`Map.lookup` cycleOf)
  , anText = text
  }
  where
    tops = [ (G (fnModule f) (fnName f), fnModule f, ps, b) | f <- fns, let (ps, b) = function (fnParams f) (fnBody f) ]
    inner = [ (L (fnModule f) (locId l), fnModule f, qs, c) | f <- fns, Let ds _ <- universe (fnBody f), Fun l _ ps b <- ds, let (qs, c) = function ps b, not (null qs) ]
    bodies = tops ++ inner
    bodyOf = Map.fromList [ (k, b) | (k, _, _, b) <- bodies ]
    names = Map.fromList [ (L (fnModule f) (locId l), locBase l) | f <- fns, Let ds _ <- universe (fnBody f), Fun l _ _ _ <- ds ]
    types = Map.fromList [ (G (fnModule f) (fnName f), t) | f <- fns, Just t <- [fnType f] ]
    params = Map.fromList [ (k, ps) | (k, _, ps, _) <- bodies ]

    tableOf lambdas = settle (Map.fromList [ (k, map (const True) ps) | (k, _, ps, _) <- bodies, not (null ps) ])
      where
        settle t =
          let t' = Map.fromList [ (k, [ case p of { PVar v -> s `has` v; PWild -> False; _ -> True } | p <- ps ]) | (k, m, ps, b) <- bodies, not (null ps), let s = must lambdas t m b ]
          in if t' == t then t else settle (Map.intersectionWith (zipWith (&&)) t t')
    table = tableOf InLambdas
    outside = tableOf AtOnce

    -- cycles of calls
    cycleOf = Map.fromList [ (k, i) | (i, CyclicSCC ks) <- zip [0 :: Int ..] (stronglyConnComp [ (k, k, calls m b) | (k, m, _, b) <- bodies ]), k <- ks ]
    calls m b = mapMaybe (key m) (universe b)

    ofFn f = foldMap (visit [G m (fnName f)]) [fnBody f]
      where
        m = fnModule f
        place target c under what e = Place target c under m (fnLine f) (fnName f) what e (text e)
        -- for what is used only inside a function, work alone is no reason to delay it (T5.Delay): nearly every step of an action is one
        listed True = maybe False (\c -> coClass c /= "work" || coGrows c)
        listed False = const True

        visit around e = here ++ below
          where
            (h, as) = unApp e
            below = case e of
              Let ds b -> concat [ visit (case d of { Fun l _ _ _ -> L m (locId l) : around; _ -> around }) (decBody d) | d <- ds ] ++ visit around b
              _ | null as -> concatMap (visit around) (children e)
                | otherwise -> concatMap (visit around) (children h ++ as)
            here = case e of
              Let ds b -> [ place (Value m (locId v) (Set.fromList (map locId vs))) c under (intercalate ", " (map locBase vs)) (decBody d)
                          | let used = closed InLambdas table ds (must InLambdas table m b), let used' = closed AtOnce outside ds (must AtOnce outside m b)
                          , d <- ds, value d, vs@(v : _) <- [decVars d], let under = any (used `has`) vs, not (any (used' `has`) vs)
                          , let c = cost m around (decBody d), listed under c ]
              _ | Just k <- key m h, Just flags <- Map.lookup k table, Just flags' <- Map.lookup k outside, not (null as) ->
                    [ place (Param k i) c under (nameOf k ++ " " ++ paramName k i) a
                    | (i, a, (under, False)) <- zip3 [0 ..] as (zip flags flags'), not (closureType (param k i)), let c = cost m around a, listed under c ]
                | Var (Ref home _ "foldr") <- h, home `elem` ["List", "T5.Map", "T5.Set", "String"], Lam ps b : _ <- as, PVar acc : _ <- reverse ps, not (must InLambdas table m b `has` acc) ->
                    [ place Fold (Just (Cost "work" (if not (null around) then 40 else 0) False "")) False home b ]
              _ -> []
        value = \case { Fun _ _ [] (Lam _ _) -> False; Fun _ _ (_ : _) _ -> False; _ -> True }
        closed lambdas t ds s = let s' = joins (s : [ must lambdas t m (decBody d) | d <- ds, any (s `has`) (decVars d) ]) in case (s, s') of
          (These a, These b) | IS.size a /= IS.size b -> closed lambdas t ds s'
          _ -> s'

    cost m around e
          | closure m e || small m e = Nothing
          | k : _ <- looping = Just (Cost "recursion" (1000 + size') True (nameOf k))
          | Var r : _ <- filter partial (map snd direct) = Just (Cost "may crash" (500 + size') True (refHome r ++ "." ++ refName r))
          | k : _ <- filter crashesInside callees = Just (Cost "may crash inside" (200 + size') True (nameOf k))
          | otherwise = Just (Cost "work" size' (or [ grows m h && not (Set.null (locals call)) | (call, h) <- direct ]) "")
          where
            direct = eagerCalls e
            callees = mapMaybe (key m . snd) direct
            crashesInside k = maybe False (any (partial . snd) . eagerCalls) (Map.lookup k bodyOf)
            looping = filter (\k -> maybe False (`elem` mapMaybe (`Map.lookup` cycleOf) around) (Map.lookup k cycleOf)) callees
            size' = min 20 (length callees) + (if any (`Map.member` cycleOf) callees || any (loop . snd) direct then 40 else 0) + (if any (`Map.member` cycleOf) around then 20 else 0)

    text e = take 150 (clean (unwords (drop 2 (words (unlines (printTop (Names Set.empty Set.empty) (TopFun "x" Nothing [] e)))))))
    clean s = case s of
      [] -> []
      _ | "t5_UNBOUND_" `isPrefixOf` s -> clean (drop 11 s)
      c : cs -> c : clean cs

    nameOf k = case k of { G h n -> h ++ "." ++ n; L _ _ -> "local " ++ fromMaybe "?" (Map.lookup k names) }
    paramName k i = case drop i (fromMaybe [] (Map.lookup k params)) of { PVar v : _ -> locBase v; _ -> "_" }
    param k i = case drop i (maybe [] (fst . arrows) (Map.lookup k types)) of { t : _ -> Just (home k, t); _ -> Nothing }
    home k = case k of { G h _ -> h; L h _ -> h }

    -- calls whose work can grow with the input: what loops itself, and what no one knows
    grows m h = case h of
      _ | cheap m h || partial h -> False
        | loop h -> True
        | Just k <- key m h, Map.member k bodyOf || Map.member k params -> Map.member k cycleOf || Set.member k growing
      Var r | isConName (refName r) -> False
      _ -> True
    growing = more Set.empty
    more known = let known' = Set.fromList [ k | (k, m, _, b) <- bodies, any (known `reaches` m) (map snd (eagerCalls b)) ] in if Set.size known' == Set.size known then known else more known'
    reaches known m h = case h of
      _ | cheap m h || partial h -> False
        | loop h -> True
        | Just k <- key m h, Map.member k bodyOf || Map.member k params -> Map.member k cycleOf || Set.member k known
      Var r -> not (isConName (refName r))
      _ -> True

    partial = \case
      Var (Ref h _ n) -> h == "T5.Crash" || (h == "T5.Map" && n `elem` ["index", "require", "findMin", "findMax"]) || (h == "T5.Set" && n `elem` ["findMin", "findMax"]) || h == "T5.Array" && n == "get"
        || (h == "T5.List" && n `elem` ["head", "last", "init", "tail", "index", "maximum", "minimum", "maximumBy", "minimumBy", "foldr1", "foldl1"])
      _ -> False
    loop = \case
      Var (Ref h _ n) -> h `elem` ["List", "T5.List", "T5.Map", "T5.Set", "T5.Graph", "String", "T5.String", "T5.EditDistance"] && not (cheapName h n)
      _ -> False

    -- a function, or an action: to build it is no work
    closureType t = maybe False (uncurry functionLike) t
    functionLike m t = case t of
      TFun _ _ -> True
      TCon r _ | refName r `elem` ["IO", "State", "StateResult", "StateM", "Parser", "Decoder", "Solver", "Task", "Tracker", "Extractor", "Unify", "Chomper", "Builder", "Doc"] -> True
               | refName r == "Result" && "Reporting" `isInfixOf` refHome r -> True
               | refName r == "M" && "Store" `isInfixOf` refHome r -> True
               | let h = if refHome r == "" then m else refHome r, Just u <- Map.lookup (h, refName r) aliases -> functionLike h u
      _ -> False
    closure m e = case e of
      Lam _ _ -> True
      Bind c _ _ _ -> monadModule c
      If _ a b -> closure m a && closure m b
      Case _ as -> all (closure m . snd) as
      Let _ b -> closure m b
      Bin o _ _ -> o `elem` ["<<", ">>"]
      _ -> case unApp e of
        (Var r, as) | refHome r `elem` ["T5.State", "T5.StateM", "T5.StateResult", "T5.IO", "Kernel.IO", "Kernel.Doc", "Kernel.Builder"] -> True
                    | Just k <- key m (Var r), Just t <- Map.lookup k types -> let (ps, res) = arrows t in length ps > length as || functionLike (home k) res
        (Local l, as) | Just ps <- Map.lookup (L m (locId l)) params -> length ps > length as
        _ -> False

    -- no work worth a lambda: constructors, arithmetic, a lookup, and project functions of only such
    small m e = all (cheap m . snd) (eagerCalls e) && size e < 60
    cheap m h = case h of
      Var r | isConName (refName r) -> True
            | cheapName (refHome r) (refName r) -> True
      _ -> maybe False (`Set.member` cheapOnes) (key m h)
    cheapName h n = h `elem` ["Basics", "Bitwise64", "Char", "Tuple", "T5.Prim", "T5.Int", "T5.Char", "Word8", "Word16", "Word32", "Word64", "Int8", "Int16", "Int32", "Maybe", "T5.Maybe", "Embedded"]
      || n `elem` ["empty", "isEmpty", "null", "member", "lookup", "get", "singleton", "size", "insert", "cons", "uncons", "fromInt", "fromChar", "drop"] && h `elem` ["T5.Map", "T5.Set", "List", "String", "Array", "Vector", "T5.List"]
    cheapOnes = grow (4 :: Int) Set.empty
    grow n known | n == 0 = known
                 | otherwise = grow (n - 1) (Set.fromList [ k | (k, m, _, b) <- bodies, not (Map.member k cycleOf), size b < 60, all (\(_, h) -> ok known m h) (eagerCalls b) ])
    ok known m h = case h of
      Var r | isConName (refName r) || cheapName (refHome r) (refName r) -> True
      _ -> maybe False (`Set.member` known) (key m h)


-- | What is computed when the expression is, not the bodies of lambdas: the calls, and the names that stand alone.
eagerCalls :: Exp -> [(Exp, Exp)]
eagerCalls e = case e of
  Lam _ _ -> []
  Bin o a _ | o `elem` ["&&", "||"] -> eagerCalls a
  Let ds b -> concat [ eagerCalls (decBody d) | d <- ds, case d of { Fun _ _ (_ : _) _ -> False; _ -> True } ] ++ eagerCalls b
  Bind c a _ b -> eagerCalls a ++ (if monadModule c then [] else eagerCalls b)
  _ -> case unApp e of
    (h, as@(_ : _)) -> (e, h) : concatMap eagerCalls (children h ++ as)
    _ -> [ (e, e) | Var _ <- [e] ] ++ concatMap eagerCalls (children e)


-- | The same for the locals.
eagerLocals :: Exp -> Set.Set Int
eagerLocals = \case
  Local l -> Set.singleton (locId l)
  Lam _ _ -> Set.empty
  Let ds b -> Set.unions (eagerLocals b : [ eagerLocals (decBody d) | d <- ds, case d of { Fun _ _ (_ : _) _ -> False; _ -> True } ])
  Bind c a _ b | monadModule c -> eagerLocals a
               | otherwise -> Set.union (eagerLocals a) (eagerLocals b)
  e -> Set.unions (map eagerLocals (children e))


-- | A monad that is a function: the rest of a `do` block runs when the action does.
monadModule :: Exp -> Bool
monadModule = \case
  Var r -> refHome r `notElem` ["Maybe", "Result", "List", "T5.Maybe", "T5.Either", "T5.List", "T5.Identity"]
  _ -> True


arrows :: Typ -> ([Typ], Typ)
arrows = \case { TFun a b -> let (as, r) = arrows b in (a : as, r); t -> ([], t) }
