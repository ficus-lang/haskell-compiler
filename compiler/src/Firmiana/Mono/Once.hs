{-# OPTIONS_GHC -Wall #-}
{-# LANGUAGE PatternGuards #-}
module Firmiana.Mono.Once
  ( Group(..)
  , silence
  , silenceTops
  , Loggers
  , loggers
  , logsAtStart
  , floats
  , hushKernelId
  )
  where


-- Firmiana ONCE-c (docs/notes/COMPAT-ONCE.md): Debug.log is silent while a later instance of a value is evaluated.
--
-- Elm evaluates the right-hand side of a definition once. The specializer evaluates it once per type that a polymorphic value is
-- used at (Spec.Expr specLet and specDestructPoly; a clone per key at the top level). Elm is pure, so the only thing to see is that a
-- `Debug.log` in it prints once per type. Here one instance of each value prints, as in Elm, and the others are evaluated with
-- a counter raised (`fmn_hushed`, runtime/fmn_debug.h; per thread with FMN_MT):
--
--     hush 1; let _hush = <right-hand side> in (hush -1; _hush)
--
-- A function that the value holds runs later, when the counter is down, and prints as usual. The instance that prints is evaluated
-- first (a crash comes after the lines that Elm prints before it), and for a `number` it is the one at Float: Elm's value is a
-- double (`2 ^ 70` is 0 at Int).
--
-- Only where a Debug.log can be reached: from the clone by its references, or through a function among the variables it captures
-- (any captured reference counts, when the program has a Debug.log at all). Every other program is returned as it is.


import qualified Data.List as List
import qualified Data.Map.Strict as Map
import Data.Maybe (fromMaybe)
import qualified Data.Set as Set

import Firmiana.Mono.Class (Class(..), Key(..), KeyPart(..), MType(..))
import Firmiana.Mono.CliProgram (mapChildren)
import Firmiana.Mono.Free (captures, patBinders, refClass)
import Firmiana.Mono.Ir


-- | the instances of one `let`, all bound in the body of the clone `owner`
data Group
  = Values CloneId [CloneId]
      -- ^ `let _pvK = K () in ..` for each clone K (Spec.Expr specLet)
  | Patterns CloneId [([String], Maybe CloneId, [KeyPart])]
      -- ^ `case rhs of p -> ..` for each: the variables that p binds, the clone that rhs calls (Nothing: rhs stands there), the types
      -- of the instance (Spec.Expr specDestructPoly)


hushKernelId :: String
hushKernelId = "firmiana:Debug.hush"


-- WHERE A DEBUG.LOG CAN BE REACHED


-- | the clones that can reach a Debug.log by their references; Nothing: the program has none
type Loggers = Maybe (Set.Set CloneId)


loggers :: Map.Map CloneId MDef -> Loggers
loggers done
  | null direct = Nothing
  | otherwise = Just (go (Set.fromList direct) direct)
  where
    direct = [ c | (c, d) <- Map.toList done, maybe False hasLog (mdBody d) ]
    users = Map.fromListWith (++) [ (r, [c]) | (c, d) <- Map.toList done, r <- maybe [] exprRefs (mdBody d) ]
    go seen [] = seen
    go seen (c : cs) =
      let new = Set.toList (Set.fromList [ u | u <- Map.findWithDefault [] c users, not (Set.member u seen) ])
      in go (List.foldl' (flip Set.insert) seen new) (new ++ cs)


hasLog :: MExpr -> Bool
hasLog e =
  case mNode e of
    MKernel "elm/core:Debug.log" _ -> True
    _ -> any hasLog (children e)


-- | a top level value whose evaluation may print
logsAtStart :: Loggers -> MDef -> Bool
logsAtStart logs d = mdKind d == Value && maybe False (Set.member (mdClone d)) logs


-- LETS


-- | the groups of the lets specialized so far: the instance that prints goes first, the others are silent
silence :: [Group] -> Map.Map CloneId MDef -> Map.Map CloneId MDef
silence groups done
  | null several = done
  | otherwise =
      case loggers done of
        Nothing -> done
        Just logs ->
          let caps = captures (Map.elems done)
              mayLog c = Set.member c logs || any (refClass . snd) (Map.findWithDefault [] c caps)
          in List.foldl' (one mayLog) done several
  where
    several = filter (\g -> case g of { Values _ ks -> length ks > 1; Patterns _ ps -> length ps > 1 }) groups


one :: (CloneId -> Bool) -> Map.Map CloneId MDef -> Group -> Map.Map CloneId MDef
one mayLog done group =
  case group of
    Values owner ks
      | any mayLog ks
      , loud : quiet <- printsFirst [ (floats (maybe [] (keyParts . mdKey) (Map.lookup k done)), k) | k <- ks ] ->
          List.foldl' (flip (Map.adjust hushClone))
            (Map.adjust (onBody (lets (Set.fromList (map pv ks)) (pv loud))) owner done)
            quiet
    Patterns owner ps
      | or [ mayLog (fromMaybe owner c) | (_, c, _) <- ps ]
      , (names, _) : quiet <- printsFirst [ (floats parts, (ns, c)) | (ns, c, parts) <- ps ] ->
          let standing = concat [ ns | (ns, Nothing) <- quiet ]
              all' = Set.fromList (concat [ ns | (ns, _, _) <- ps ])
          in List.foldl' (flip (Map.adjust hushClone))
               (Map.adjust (onBody (cases all' names (Set.fromList standing))) owner done)
               [ c | (_, Just c) <- quiet ]
    _ -> done
  where
    pv (CloneId k) = "_pv" ++ show k
    keyParts (Key parts) = parts


-- the instances, the one that prints first: that with the most variables at Float, else the first
printsFirst :: [(Int, a)] -> [a]
printsFirst xs =
  case List.sortOn (\(i, (n, _)) -> (negate n, i)) (zip [0 :: Int ..] xs) of
    (i, (_, x)) : _ -> x : [ y | (j, (_, y)) <- zip [0 ..] xs, j /= i ]
    [] -> []


floats :: [KeyPart] -> Int
floats parts = length [ () | p <- parts, isFloat p ]
  where
    isFloat p = case p of { ByType (TyCon "elm/core:Basics.Float" []) -> True; ByClass CF64 -> True; _ -> False }


onBody :: (MExpr -> MExpr) -> MDef -> MDef
onBody f d = d { mdBody = fmap f (mdBody d) }


-- in the chain of `let`s that binds these variables, the one of `loud` goes first
lets :: Set.Set String -> String -> MExpr -> MExpr
lets names loud e =
  case mNode e of
    MLetVal n _ _ | Set.member n names ->
      let (binds, body) = chain e
          (first, rest) = List.partition ((== loud) . fst) binds
      in foldr (\(x, v) acc -> MExpr (mRep acc) (MLetVal x v acc)) body (first ++ rest)
    _ -> mapChildren (lets names loud) e
  where
    chain x =
      case mNode x of
        MLetVal n v b | Set.member n names -> let (bs, end) = chain b in ((n, v) : bs, end)
        _ -> ([], x)


-- the same for the chain of `case`s of a let pattern; a silent right-hand side that stands there is hushed there
cases :: Set.Set String -> [String] -> Set.Set String -> MExpr -> MExpr
cases names loud standing e
  | Just _ <- link e =
      let (binds, body) = chain e
          (first, rest) = List.partition (\(p, _) -> any (`elem` loud) (bound p)) binds
          put (p, s) acc = MExpr (mRep acc) (MCase (if any (`Set.member` standing) (bound p) then hush (concat (take 1 (bound p))) s else s) [(p, acc)])
      in foldr put body (first ++ rest)
  | otherwise = mapChildren (cases names loud standing) e
  where
    bound = map fst . patBinders
    link x =
      case mNode x of
        MCase s [(p, b)] | any (`Set.member` names) (bound p) -> Just (p, s, b)
        _ -> Nothing
    chain x =
      case link x of
        Just (p, s, b) -> let (bs, end) = chain b in ((p, s) : bs, end)
        Nothing -> ([], x)


-- TOP LEVEL VALUES


-- | the clones in the order they are initialised: of the instances of one value, the first prints
silenceTops :: Loggers -> [MDef] -> [MDef]
silenceTops logs defs
  | null [ () | ds <- Map.elems instances, length ds > 1 ] = defs
  | otherwise = snd (List.mapAccumL step Set.empty defs)
  where
    counts d = logsAtStart logs d && mdLifted d == Nothing
    instances = Map.fromListWith (++) [ (mdName d, [d]) | d <- defs, counts d ]
    -- (the values that Firmiana.Mono.WrapperMain makes can share a name, without a key: they are not instances)
    step seen d
      | not (counts d) || mdKey d == Key [] = (seen, d)
      | Set.member (mdName d) seen = (seen, hushClone d)
      | otherwise = (Set.insert (mdName d) seen, d)


hushClone :: MDef -> MDef
hushClone d = onBody (hush (show n)) d
  where CloneId n = mdClone d


-- (the name is made unique in the program, as every local name is)
hush :: String -> MExpr -> MExpr
hush label e =
  step 1 (MExpr c (MLetVal name e (step (-1) (MExpr c (MLocal name)))))
  where
    name = "_hush" ++ label
    c = mRep e
    step n b = MExpr c (MSeq (MExpr CUnit (MCall (MExpr CRef (MKernel hushKernelId (Key []))) [MExpr CI64 (MLit (LInt n))])) b)
