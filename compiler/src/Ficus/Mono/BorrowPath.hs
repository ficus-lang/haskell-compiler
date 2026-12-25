{-# OPTIONS_GHC -Wall #-}
{-# LANGUAGE PatternGuards #-}
module Ficus.Mono.BorrowPath
  ( pathRule
  , pathOwned
  , groupTailOwned
  )
  where


-- PERF-borrow (docs/notes/PERF-BORROW.md): the path rule, which narrows the hybrid rule of Ficus.Mono.Borrow.
--
-- The hybrid rule owns a parameter matched against a recursive type when a part of it is consumed SOMEWHERE in the body and a part goes
-- to a recursive call SOMEWHERE. It is there for functions that take a value apart and build a new one (`insertHelp`, `List.map`): they
-- do both on one path, and owning the value lets them reuse its cells. `Dict.get` does them on different paths (`Just value` on one, the
-- recursion on the others), so owning only costs it counts. `pathOwned` keeps the parameters for which one path does both.
--
-- `groupTailOwned` keeps the stack of a recursive group as it was: a tail call that gives a borrowed parameter a value the caller has to
-- drop after the call is no longer a tail call. Ficus.Mono.Borrow.tailBad covers the calls of a function to itself.


import Data.Bits ((.|.))
import qualified Data.Map.Strict as Map
import qualified Data.Set as Set
import System.Environment (lookupEnv)
import System.IO.Unsafe (unsafePerformIO)

import Ficus.DevBuild (production)
import Ficus.Mono.Free (patBinders)
import Ficus.Mono.Ir


-- | on unless `FICUS_NO_BORROW_PATH=1` (the C is then that of the compiler before this rule, byte for byte)
pathRule :: () -> Bool
pathRule () =
  production () && pathRuleEnv


{-# NOINLINE pathRuleEnv #-}
pathRuleEnv :: Bool
pathRuleEnv = unsafePerformIO (fmap (/= Just "1") (lookupEnv "FICUS_NO_BORROW_PATH"))


-- | what a path does with the parts of a parameter, a sum: 1 consumes one, 2 gives one to a recursion. An Int and no pair of Bool: the
-- translator to Ficus (ficus-tools/t5) has no Bool in the key of a Set.
type Does = Int


does_ :: Bool -> Bool -> Does
does_ consumed given =
  (if consumed then 1 else 0) + (if given then 2 else 0)


both :: Does
both = 3


-- | is there a path through the body that consumes a part of the parameter `q` (a pattern variable taken from it, through any number of
-- matches) and also gives `q` or a part of it to a recursion? A path takes one arm of each `if` and `case`; an argument of an owned
-- parameter of a recursive call does both. `consumes` is `Ficus.Mono.Borrow.ownedVars`; `recurses` gives the variables an expression
-- hands to a recursion. The answer can only change from no to yes when more parameters are owned, as the fixed point needs.
pathOwned :: (MExpr -> Set.Set String) -> (MExpr -> Set.Set String) -> MExpr -> String -> Bool
pathOwned consumes recurses body0 q = Set.member both (walk Set.empty body0)
  where
    walk :: Set.Set String -> MExpr -> Set.Set Does
    walk parts e
      | not (branches e) = does parts e
      | otherwise =
          case mNode e of
            MIf bs f -> foldr (\(c, b) rest -> andThen (walk parts c) (Set.union (walk parts b) rest)) (walk parts f) bs
            MCase s bs ->
              andThen (case mNode s of { MLocal _ -> nothing; _ -> walk parts s })
                      (Set.unions [ walk (partsIn s p) b | (p, b) <- bs ])
            MLetVal _ v b -> andThen (walk parts v) (walk parts b)
            MSeq a b -> andThen (walk parts a) (walk parts b)
            -- a call, constructor, record ..: what the node itself does, and its arguments that do not branch; then each argument that
            -- does. A recursive call gets every variable that a branching argument names
            _ ->
              let here = does_ (meets parts (consumes (cutBranches (const (MLit (LInt 0))) e))) (handsOver parts (cutBranches (MTuple . leaves) e))
              in foldr (andThen . walk parts) (Set.singleton here) (filter branches (children e))
      where
        partsIn s p =
          case mNode s of
            MLocal n | n == q || Set.member n parts -> foldr (Set.insert . fst) parts (patBinders p)
            _ -> parts
    nothing = Set.singleton 0
    does parts e = Set.singleton (does_ (meets parts (consumes e)) (handsOver parts e))
    handsOver parts e = let given = recurses e in Set.member q given || meets parts given
    meets a b = not (Set.null (Set.intersection a b))
    andThen xs ys
      | Set.member both xs = xs                 -- the answer is known
      | otherwise = Set.fromList [ x .|. y | x <- Set.toList xs, y <- Set.toList ys ]


-- | does the expression contain an `if` or a `case`?
branches :: MExpr -> Bool
branches e =
  case mNode e of
    MIf _ _ -> True
    MCase _ _ -> True
    _ -> any branches (children e)


-- | the node with something that does not branch in the place of each child that does
cutBranches :: (MExpr -> MNode) -> MExpr -> MExpr
cutBranches instead e =
  e { mNode =
        case mNode e of
          MCall f as -> MCall (cut f) (map cut as)
          MLam ps b -> MLam ps (cut b)
          MAccess r f i -> MAccess (cut r) f i
          MUpdate r fs -> MUpdate (cut r) (map (fmap cut) fs)
          MRecord fs -> MRecord (map (fmap cut) fs)
          MTuple xs -> MTuple (map cut xs)
          MList xs -> MList (map cut xs)
          node -> node }
  where
    cut x = if branches x then x { mNode = instead x } else x


-- | the variables and functions that an expression names
leaves :: MExpr -> [MExpr]
leaves e =
  case mNode e of
    MLocal _ -> [e]
    MGlobal _ -> [e]
    _ -> concatMap leaves (children e)


-- | the parameters that the path rule made borrowed (owned in `before`, the result of the rules without it) and that must be owned after
-- all, because the group's recursion could need more stack than before:
--
--   * another function of the group gives the parameter, in a tail call, a value that is not alive for the whole call (`badTails`: the
--     parameters of the others for which a function does this); the caller would have to drop it after the call; or
--   * a function of the group uses the function as a closure: the closure's entry drops a borrowed argument after the call.
groupTailOwned :: Map.Map CloneId Int -> Map.Map CloneId MDef -> (MDef -> [(CloneId, Int)]) -> [MDef] -> Set.Set (CloneId, Int)
groupTailOwned groups before badTails now
  | noGroupTail || Map.null freed = Set.empty
  | otherwise =
      Set.fromList
        [ (c, i)
        | d <- now, Just g <- [Map.lookup (mdClone d) groups], Set.member g freedGroups
        , (c, is) <- [ (c, [i]) | (c, i) <- badTails d ] ++ [ (c, [0 .. length (freedOf c) - 1]) | Just b <- [mdBody d], c <- closures b ]
        , Map.lookup c groups == Just g
        , i <- is, or (take 1 (drop i (freedOf c))) ]
  where
    freed =
      Map.fromList
        [ (mdClone d, fs)
        | d <- now, Map.member (mdClone d) groups, Just old <- [Map.lookup (mdClone d) before]
        , let fs = zipWith (\n o -> n == Borrowed && o == Owned) (paramOwns d) (paramOwns old), or fs ]
    freedOf c = Map.findWithDefault [] c freed
    freedGroups = Set.fromList [ g | c <- Map.keys freed, Just g <- [Map.lookup c groups] ]
    -- the functions used as values: not the head of a call with all its arguments
    closures e =
      case mNode e of
        MGlobal c -> [c]
        MCall h args | MGlobal c <- mNode h, Just d <- Map.lookup c before, length args == length (mdParams d) -> concatMap closures args
        _ -> concatMap closures (children e)


{-# NOINLINE noGroupTail #-}
-- | FAULT INJECTION (`FICUS_BORROW_MUTATE=tail`, ficus-tests/borrowpath/run.py): the rule without `groupTailOwned`; the deep mutual
-- recursion of the test must then run out of stack
noGroupTail :: Bool
noGroupTail = unsafePerformIO (fmap (== Just "tail") (lookupEnv "FICUS_BORROW_MUTATE"))
