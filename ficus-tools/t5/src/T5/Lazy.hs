{-# LANGUAGE LambdaCase #-}
-- | What Haskell computes only when it is used and Ficus always: an argument for a parameter that some paths do not use, a `let`
-- that some paths do not use, the rest of a `foldr` that its step does not use. A report only; nothing is translated here. It reads the
-- translation, so what R7 has moved into a branch and what a rule has wrapped in a lambda is not in it.
--
-- `must`: the locals that every path of an expression uses. A crash uses everything. A parameter counts as used where it is
-- passed on, except to a parameter of a project function that is not used on every path itself.
module T5.Lazy (Fn(..), Finding(..), findings) where

import Data.Graph (SCC(..), stronglyConnComp)
import qualified Data.IntSet as IS
import Data.List (intercalate, isInfixOf, isPrefixOf, sortOn)
import qualified Data.Map.Strict as Map
import Data.Maybe (fromMaybe, mapMaybe)
import qualified Data.Set as Set

import T5.Fic
import T5.Print


-- | A top level function or value, with the Ficus name of its module and its line.
data Fn = Fn { fnModule :: String, fnName :: String, fnType :: Maybe Typ, fnParams :: [Pat], fnBody :: Exp, fnLine :: Int }


data Finding = Finding { fiKind :: String, fiClass :: String, fiScore :: Int, fiModule :: String, fiLine :: Int, fiFunction :: String, fiWhere :: String, fiText :: String }


-- | A function: of a module, or local (GHC's unique in a module).
data Key = G String String | L String Int
  deriving (Eq, Ord)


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
  e -> (e, [])


key :: String -> Exp -> Maybe Key
key m = \case
  Local l -> Just (L m (locId l))
  Var r | not (isConName (refName r)) -> Just (G (if refHome r == "" then m else refHome r) (refName r))
  _ -> Nothing


must :: Table -> String -> Exp -> Must
must table m = go
  where
    go e = case e of
      Local l -> These (IS.singleton (locId l))
      App _ _ -> call
      Bin "<|" _ _ -> call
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
      Lam _ b -> go b
      _ -> joins (map go (children e))
      where
        call = case unApp e of
          (Var (Ref "T5.Crash" _ _), _) -> Every
          (f, as) | Just k <- key m f, Just flags <- Map.lookup k table -> joins (go f : [ go a | (a, u) <- zip as (flags ++ repeat True), u ])
                  | otherwise -> joins (map go (f : as))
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


findings :: Map.Map (String, String) Typ -> [Fn] -> [Finding]
findings aliases fns = sortOn (negate . fiScore) (concatMap ofFn fns)
  where
    tops = [ (G (fnModule f) (fnName f), fnModule f, ps, b) | f <- fns, let (ps, b) = function (fnParams f) (fnBody f) ]
    inner = [ (L (fnModule f) (locId l), fnModule f, qs, c) | f <- fns, Let ds _ <- universe (fnBody f), Fun l _ ps b <- ds, let (qs, c) = function ps b, not (null qs) ]
    bodies = tops ++ inner
    bodyOf = Map.fromList [ (k, b) | (k, _, _, b) <- bodies ]
    names = Map.fromList [ (L (fnModule f) (locId l), locBase l) | f <- fns, Let ds _ <- universe (fnBody f), Fun l _ _ _ <- ds ]
    types = Map.fromList [ (G (fnModule f) (fnName f), t) | f <- fns, Just t <- [fnType f] ]
    params = Map.fromList [ (k, ps) | (k, _, ps, _) <- bodies ]

    table = settle (Map.fromList [ (k, map (const True) ps) | (k, _, ps, _) <- bodies, not (null ps) ])
    settle t =
      let t' = Map.fromList [ (k, [ case p of { PVar v -> s `has` v; PWild -> False; _ -> True } | p <- ps ]) | (k, m, ps, b) <- bodies, not (null ps), let s = must t m b ]
      in if t' == t then t else settle (Map.intersectionWith (zipWith (&&)) t t')

    -- cycles of calls
    cycleOf = Map.fromList [ (k, i) | (i, CyclicSCC ks) <- zip [0 :: Int ..] (stronglyConnComp [ (k, k, calls m b) | (k, m, _, b) <- bodies ]), k <- ks ]
    calls m b = mapMaybe (key m) (universe b)

    ofFn f = foldMap (visit [G m (fnName f)]) [fnBody f]
      where
        m = fnModule f
        finding kind cls score what e = Finding kind cls score m (fnLine f) (fnName f) what (text e)

        visit around e = here ++ below
          where
            (h, as) = unApp e
            below = case e of
              Let ds b -> concat [ visit (case d of { Fun l _ _ _ -> L m (locId l) : around; _ -> around }) (decBody d) | d <- ds ] ++ visit around b
              _ | null as -> concatMap (visit around) (children e)
                | otherwise -> concatMap (visit around) (children h ++ as)
            here = case e of
              Let ds b -> [ finding "let" c s (intercalate ", " (map locBase (decVars d))) (decBody d)
                          | let used = closed ds (must table m b), d <- ds, value d, not (any (used `has`) (decVars d)), Just (c, s) <- [cost around (decBody d)] ]
              _ | Just k <- key m h, Just flags <- Map.lookup k table, not (null as) ->
                    [ finding "argument" c s (nameOf k ++ " " ++ paramName k i) a
                    | (i, a, False) <- zip3 [0 ..] as flags, not (closureType (param k i)), Just (c, s) <- [cost around a] ]
                | Var (Ref home _ "foldr") <- h, home `elem` ["List", "T5.Map", "T5.Set", "String"], Lam ps b : _ <- as, PVar acc : _ <- reverse ps, not (must table m b `has` acc) ->
                    [ finding "foldr" "work" (if not (null around) then 40 else 0) home b ]
              _ -> []
        value = \case { Fun _ _ [] (Lam _ _) -> False; Fun _ _ (_ : _) _ -> False; _ -> True }
        closed ds s = let s' = joins (s : [ must table m (decBody d) | d <- ds, any (s `has`) (decVars d) ]) in case (s, s') of
          (These a, These b) | IS.size a /= IS.size b -> closed ds s'
          _ -> s'

        cost around e
          | closure m e || small m e = Nothing
          | loops = Just ("recursion", 1000 + size')
          | any (partial . snd) direct = Just ("may crash", 500 + size')
          | any crashesInside callees = Just ("may crash inside", 200 + size')
          | otherwise = Just ("work", size')
          where
            direct = eager e
            callees = mapMaybe (key m . snd) direct
            crashesInside k = maybe False (any (partial . snd) . eager) (Map.lookup k bodyOf)
            loops = any (\k -> maybe False (`elem` mapMaybe (`Map.lookup` cycleOf) around) (Map.lookup k cycleOf)) callees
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

    -- what is computed when the expression is: not the bodies of lambdas
    eager e = case e of
      Lam _ _ -> []
      Bin o a _ | o `elem` ["&&", "||"] -> eager a
      Let ds b -> concat [ eager (decBody d) | d <- ds, case d of { Fun _ _ (_ : _) _ -> False; _ -> True } ] ++ eager b
      Bind c a _ b -> eager a ++ (if monadModule c then [] else eager b)
      _ -> case unApp e of
        (h, as@(_ : _)) -> (e, h) : concatMap eager (children h ++ as)
        _ -> [ (e, e) | isGlobal e ] ++ concatMap eager (children e)
    isGlobal = \case { Var _ -> True; _ -> False }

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
    monadModule c = case c of
      Var r -> refHome r `notElem` ["Maybe", "Result", "List", "T5.Maybe", "T5.Either", "T5.List", "T5.Identity"]
      _ -> True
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
    small m e = all (cheap m . snd) (eager e) && size e < 60
    cheap m h = case h of
      Var r | isConName (refName r) -> True
            | cheapName (refHome r) (refName r) -> True
      _ -> maybe False (`Set.member` cheapOnes) (key m h)
    cheapName h n = h `elem` ["Basics", "Bitwise64", "Char", "Tuple", "T5.Prim", "T5.Int", "T5.Char", "Word8", "Word16", "Word32", "Word64", "Int8", "Int16", "Int32", "Maybe", "T5.Maybe", "Embedded"]
      || n `elem` ["empty", "isEmpty", "null", "member", "lookup", "get", "singleton", "size", "insert", "cons", "uncons", "fromInt", "fromChar", "drop"] && h `elem` ["T5.Map", "T5.Set", "List", "String", "Array", "Vector", "T5.List"]
    cheapOnes = grow (4 :: Int) Set.empty
    grow n known | n == 0 = known
                 | otherwise = grow (n - 1) (Set.fromList [ k | (k, m, _, b) <- bodies, not (Map.member k cycleOf), size b < 60, all (\(_, h) -> ok known m h) (eager b) ])
    ok known m h = case h of
      Var r | isConName (refName r) || cheapName (refHome r) (refName r) -> True
      _ -> maybe False (`Set.member` known) (key m h)


arrows :: Typ -> ([Typ], Typ)
arrows = \case { TFun a b -> let (as, r) = arrows b in (a : as, r); t -> ([], t) }
