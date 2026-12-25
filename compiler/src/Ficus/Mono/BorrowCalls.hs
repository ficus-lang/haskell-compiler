{-# OPTIONS_GHC -Wall #-}
{-# LANGUAGE PatternGuards #-}
module Ficus.Mono.BorrowCalls
  ( callerRule
  , Passed
  , CallFacts
  , callFacts
  , startPassed
  , morePassed
  , isPassed
  )
  where


-- REUSE-2, slice 2c (a): the reuse rule of Ficus.Mono.Borrow owns a parameter only if some call can pass it a unique value
-- (docs/notes/REUSE-2-REVIEW.md, the lisp loss).
--
-- Slice 2b owns the scrutinee of every reuse candidate. Where every caller passes a VIEW (a part of a value that the caller only
-- borrows: a tree that an interpreter walks, an element of its vector), the caller takes a count for the call, so the cell is always
-- shared: the token is never made and the call costs a dup and a drop.
--
-- The analysis gives each value a LEVEL:
--
--   0  a view: something else holds it too. A captured variable, a literal, a constructor without arguments, a top level value, a
--      variable that is used again, a parameter that is borrowed or that only gets views, and what is read out of one of these;
--   1  a new cell whose contents are views: `Just (unsafeGet i v)`, the result of `Vector.get`;
--   2  a value that may be unique with all that is in it: also whatever is not known (the results of kernels and of unknown functions).
--
-- The variables of a pattern get level 2 from a cell of level 2, and are views otherwise. The levels of the parameters (the most that
-- a call passes) and of the results of all clones are one least fixed point (`Passed`). It uses which parameters are owned, which the
-- borrow inference is finding, so it goes on in each round of that one (`morePassed`): more owned parameters only give higher levels.
-- A clone that is used as a value (a closure passes owned arguments), or that nobody in the program names, gets level 2.
--
-- A parameter that this rule leaves borrowed can cost a tail call of a recursive group: `case Vector.get i v of Just x -> pong x` has to
-- drop the `Just` after a call that borrows `x`. `Ficus.Mono.BorrowPath.groupTailOwned` owns such a parameter again (its `before` is
-- the inference without this rule).
--
-- The other rules of Ficus.Mono.Borrow are as before: they own a parameter whatever its callers pass. A wrong level can cost counts,
-- never make them wrong. `FICUS_NO_REUSE_CALLERS=1` turns the rule off.


import qualified Data.Map.Strict as Map
import Data.Maybe (isJust)
import qualified Data.Set as Set
import Ficus.DevBuild (production)
import Ficus.Mono.Class
import Ficus.Mono.Free (freeVars, patBinders, refClass)
import Ficus.Mono.Ir
import Ficus.Mono.Kernel (kernelResultBorrowed, updateKernels)
import Ficus.Mono.Reuse (appCell)
import System.Environment (lookupEnv)
import System.IO.Unsafe (unsafePerformIO)


callerRule :: () -> Bool
callerRule () =
  production () && callerRuleEnv


{-# NOINLINE callerRuleEnv #-}
callerRuleEnv :: Bool
callerRuleEnv = unsafePerformIO (fmap (/= Just "1") (lookupEnv "FICUS_NO_REUSE_CALLERS"))


-- | the levels above 0 of the parameters (clone, position) and of the results
data Passed =
  Passed
    { paParams :: Map.Map (CloneId, Int) Int
    , paResults :: Map.Map CloneId Int
    }


isPassed :: Passed -> CloneId -> Int -> Bool
isPassed p c i = Map.member (c, i) (paParams p)


-- | what the analysis needs of the program: a property of the bodies, not of the ownership
data CallFacts =
  CallFacts
    { cfCaps :: Map.Map CloneId [(String, Class)]
    , cfKinds :: Map.Map CloneId (DefKind, Int)              -- kind and number of parameters
    , cfUsers :: Map.Map CloneId [CloneId]                   -- the clones that name a clone
    , cfOpen :: Set.Set CloneId                              -- the clones whose callers are not all known
    }


callFacts :: Map.Map CloneId [(String, Class)] -> [MDef] -> CallFacts
callFacts caps clones =
  CallFacts caps kinds users (Set.union asValue (Set.fromList [ mdClone d | d <- clones, not (Map.member (mdClone d) users) ]))
  where
    kinds = Map.fromList [ (mdClone d, (mdKind d, length (mdParams d))) | d <- clones ]
    bodies = [ (mdClone d, b) | d <- clones, Just b <- [mdBody d] ]
    users = Map.fromListWith (++) [ (c, [u]) | (u, b) <- bodies, c <- Set.toList (Set.fromList (exprRefs b)) ]
    asValue = Set.fromList (concatMap (values . snd) bodies)
    -- the clones an expression names other than as the head of a call with all its arguments
    values e =
      case mNode e of
        MGlobal c -> [c]
        MCall h args | MGlobal c <- mNode h, Just (_, n) <- Map.lookup c kinds, length args == n -> concatMap values args
        _ -> concatMap values (children e)


-- | the levels for the clones as they are at the start of the inference
startPassed :: CallFacts -> [MDef] -> Passed
startPassed facts clones =
  fst (morePassed facts clones (Set.fromList (map mdClone clones)) (Passed open Map.empty))
  where
    open = Map.fromList [ ((mdClone d, i), 2) | d <- clones, Set.member (mdClone d) (cfOpen facts), i <- [0 .. length (mdParams d) - 1] ]


-- | the levels after the parameters of the clones in `dirty` changed; and the clones with a parameter that is passed (`isPassed`) only now
morePassed :: CallFacts -> [MDef] -> Set.Set CloneId -> Passed -> (Passed, Set.Set CloneId)
morePassed facts clones dirty0 passed0 = go dirty0 passed0 Set.empty
  where
    byId = Map.fromList [ (mdClone d, d) | d <- clones ]
    go dirty passed news =
      if Set.null dirty then (passed, news) else
      let found = [ (c, levelsOf facts passed d) | c <- Set.toList dirty, Just d <- [Map.lookup c byId] ]
          params = Map.fromListWith max (concatMap (snd . snd) found)
          upParams = Map.filterWithKey (\k l -> l > Map.findWithDefault 0 k (paParams passed)) params
          upResults = Map.fromList [ (c, l) | (c, (l, _)) <- found, l > Map.findWithDefault 0 c (paResults passed) ]
          firstTime = [ c | (c, i) <- Map.keys upParams, not (isPassed passed c i) ]
          next = Set.fromList (map fst (Map.keys upParams) ++ concat [ Map.findWithDefault [] c (cfUsers facts) | c <- Map.keys upResults ])
      in go next (Passed (Map.union upParams (paParams passed)) (Map.union upResults (paResults passed))) (Set.union news (Set.fromList firstTime))


type Env = Map.Map String Int                       -- the levels of the variables


type Found = [((CloneId, Int), Int)]                -- a level above 0 that a call passes to a parameter


-- | the level of the result of a clone, and what the calls in its body pass, by the ownership of its parameters as it is now
levelsOf :: CallFacts -> Passed -> MDef -> (Int, Found)
levelsOf facts passed d =
  case mdBody d of
    Nothing -> (2, [])
    Just body -> flow (Map.fromList (zipWith param [0 ..] (zip (mdParams d) (paramOwns d)))) Set.empty body
  where
    param i ((n, _), o) = (n, if o == Owned then Map.findWithDefault 0 (mdClone d, i) (paParams passed) else 0)
    free e = Map.keysSet (freeVars (cfCaps facts) e)
    -- a variable that nothing here binds is captured: borrowed, but in a twin (Ficus.Mono.Twin)
    levelOf env n = Map.findWithDefault (if mdCapsOwned d then 2 else 0) n env
    -- the arrays that the body updates: an element read from one of them may be moved out of it (S6, TAKE; the update uses the array
    -- again). Any other element has the array's count beside its own, unless the array dies with the read
    updated = Set.fromList (maybe [] updates (mdBody d))
    updates e =
      (case mNode e of
         MCall h args | MKernel name _ <- mNode h, Just i <- lookup name updateKernels, i < length args, MLocal t <- mNode (args !! i) -> [t]
         _ -> [])
      ++ concatMap updates (children e)
    -- `live`: the variables used after the expression
    flow :: Env -> Set.Set String -> MExpr -> (Int, Found)
    flow env live e =
      case mNode e of
        MLit _ -> (0, [])
        MCtor _ _ _ -> (0, [])
        MKernel _ _ -> (0, [])
        MLocal n -> (if refClass (mRep e) && not (Set.member n live) then levelOf env n else 0, [])
        MGlobal c -> (case Map.lookup c (cfKinds facts) of { Just (Value, _) -> 0; _ -> 2 }, [])
        MCall h args ->
          let rs = inOrder env live args
              found = concatMap snd rs
              ls = map fst rs
          in
          case mNode h of
            MGlobal c | Just (Function, n) <- Map.lookup c (cfKinds facts), n == length args ->
              (Map.findWithDefault 0 c (paResults passed), [ ((c, i), l) | (i, a, l) <- zip3 [0 ..] args ls, refClass (mRep a), l > 0 ] ++ found)
            MKernel name _
              | kernelResultBorrowed name -> (element env live args ls, found)
              | otherwise -> (if isJust (appCell e) then cell args ls else 2, found)
            MCtor _ _ _ -> (cell args ls, found)
            _ -> (2, snd (flow env live h) ++ found)
        MIf bs f -> chain env live bs f
        MLetVal n v b ->
          let (l, xs) = flow env (Set.union live (Set.delete n (free b))) v
              (l', ys) = flow (Map.insert n l env) live b
          in (l', xs ++ ys)
        MSeq a b ->
          let (_, xs) = flow env (Set.union live (free b)) a
              (l, ys) = flow env live b
          in (l, xs ++ ys)
        MCase s bs ->
          let after = Set.unions (live : [ Set.difference (free b) (Set.fromList (map fst (patBinders p))) | (p, b) <- bs ])
              (l, xs) = flow env after s
              -- the owner of the pattern variables may be used in a branch: on a path where it is not (S6) they get its counts
              from = case mNode s of { MLocal n -> levelOf env n; _ -> l }
              inside = case mRep s of { CStruct _ -> from; _ -> if from == 2 then 2 else 0 }
              rs = [ flow (foldr (\(n, _) m -> Map.insert n inside m) env (patBinders p)) live b | (p, b) <- bs ]
          in (maximum (0 : map fst rs), xs ++ concatMap snd rs)
        MAccess r _ _ -> flow env live r
        MTuple xs -> struct (inOrder env live xs)
        MRecord fs -> struct (inOrder env live (map snd fs))
        MList [] -> (0, [])
        MList xs -> let rs = inOrder env live xs in (cell xs (map fst rs), concatMap snd rs)
        _ -> (2, concatMap snd (inOrder env live (children e)))
    inOrder env live xs = zipWith (flow env) (drop 1 (scanr (\x l -> Set.union (free x) l) live xs)) xs
    struct rs = (maximum (0 : map fst rs), concatMap snd rs)
    -- a new cell; a struct in a field is in a box of its own
    cell args ls = if or [ l > 0 || isStruct (mRep a) | (a, l) <- zip args ls ] then 2 else 1
    isStruct c = case c of { CStruct _ -> True; _ -> False }
    element env live args ls =
      let l = case args of
                [_, a] | MLocal t <- mNode a -> if Set.member t updated || not (Set.member t live) then levelOf env t else 0
                _ -> maximum (0 : ls)
      in if l == 2 then 2 else 0
    chain env live bs f =
      case bs of
        [] -> flow env live f
        (c, b) : rest ->
          let after = Set.unions (live : free b : free f : [ Set.union (free c') (free b') | (c', b') <- rest ])
              (_, xs) = flow env after c
              (l, ys) = flow env live b
              (l', zs) = chain env live rest f
          in (max l l', xs ++ ys ++ zs)
