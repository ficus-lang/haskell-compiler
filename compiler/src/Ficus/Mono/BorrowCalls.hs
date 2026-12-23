{-# OPTIONS_GHC -Wall #-}
{-# LANGUAGE PatternGuards #-}
module Ficus.Mono.BorrowCalls
  ( callerRule
  , openParams
  , passedOwned
  )
  where


-- REUSE-2, slice 2c (a): the reuse rule of Ficus.Mono.Borrow owns a parameter only if some call can pass it a unique value
-- (docs/notes/REUSE-2-REVIEW.md, the lisp loss).
--
-- Slice 2b owns the scrutinee of every reuse candidate. Where every caller passes a VIEW (a part of a value that the caller only
-- borrows: a tree that an interpreter walks, an element of its vector), the caller takes a count for the call, so the cell is always
-- shared: the token is never made and the call costs a dup and a drop.
--
-- A call passes an OWNED value when the argument is
--
--   * the result of a call, a new object, or anything else that is computed for the call; or
--   * a variable at its last use that owns a count: a parameter that is owned, a `let` of an owned value, or a pattern variable of a
--     value that is itself owned (a unique cell gives its fields away).
--
-- A view is a borrowed parameter, a captured variable, a literal, a constructor without arguments, a top level value, a field or a
-- pattern variable of one of these, and an element read from an array that is one (`unsafeGet`).
--
-- Who owns its parameters is what the inference is finding, so `passedOwned` is asked again for a clone whose parameters changed. More
-- owned parameters only give more owned arguments: the fixed point stays one. A clone that is used as a value (its closure passes
-- owned arguments), or that nobody in the program names, counts as passed owned values (`openParams`).
--
-- The other rules of Ficus.Mono.Borrow are as before: they own a parameter whatever its callers pass. `FICUS_NO_REUSE_CALLERS=1` turns
-- this one off.


import qualified Data.Map.Strict as Map
import qualified Data.Set as Set
import Ficus.Mono.Class
import Ficus.Mono.Free (freeVars, patBinders, refClass)
import Ficus.Mono.Ir
import Ficus.Mono.Kernel (kernelResultBorrowed)
import System.Environment (lookupEnv)
import System.IO.Unsafe (unsafePerformIO)


{-# NOINLINE callerRule #-}
callerRule :: Bool
callerRule = unsafePerformIO (fmap (/= Just "1") (lookupEnv "FICUS_NO_REUSE_CALLERS"))


-- | the parameters of the candidates (`cands`: clones with a parameter that the reuse rule would own) whose callers are not all known
openParams :: Map.Map CloneId (Set.Set String) -> [MDef] -> Set.Set (CloneId, Int)
openParams cands clones =
  Set.fromList [ (mdClone d, i) | d <- clones, Map.member (mdClone d) cands, Set.member (mdClone d) open, i <- [0 .. length (mdParams d) - 1] ]
  where
    byId = Map.fromList [ (mdClone d, d) | d <- clones ]
    bodies = [ b | d <- clones, Just b <- [mdBody d] ]
    called = Set.fromList (concatMap exprRefs bodies)
    asValue = Set.fromList (concatMap values bodies)
    open = Set.union asValue (Set.fromList [ c | c <- Map.keys cands, not (Set.member c called) ])
    -- the clones an expression names other than as the head of a call with all its arguments
    values e =
      case mNode e of
        MGlobal c -> [c]
        MCall h args | MGlobal c <- mNode h, Just d <- Map.lookup c byId, length args == length (mdParams d) -> concatMap values args
        _ -> concatMap values (children e)


-- | the parameters (clone, position) of candidates to which a call in the body of `d` passes an owned value, by `mdOwn` of `d` as it is now
passedOwned :: Map.Map CloneId MDef -> Map.Map CloneId (Set.Set String) -> Map.Map CloneId [(String, Class)] -> MDef -> Set.Set (CloneId, Int)
passedOwned byId cands caps d =
  case mdBody d of
    Just body | names body -> walk (Map.fromList [ (n, o == Owned) | ((n, _), o) <- zip (mdParams d) (paramOwns d) ]) Set.empty body
    _ -> Set.empty
  where
    names e = any (`Map.member` cands) (exprRefs e)
    free e = Map.keysSet (freeVars caps e)
    -- a variable that nothing here binds is captured: borrowed, but in a twin (Ficus.Mono.Twin)
    owns env n = Map.findWithDefault (mdCapsOwned d) n env
    bindAll o ns env = foldr (\(n, _) m -> Map.insert n o m) env ns
    -- `env`: does a variable own a count; `live`: the variables used after the expression
    walk :: Map.Map String Bool -> Set.Set String -> MExpr -> Set.Set (CloneId, Int)
    walk env live e
      | not (names e) = Set.empty
      | otherwise =
          case mNode e of
            MCall h args
              | MGlobal c <- mNode h, Map.member c cands, Just callee <- Map.lookup c byId, length args == length (mdParams callee) ->
                  Set.union (Set.fromList [ (c, i) | (i, a, after) <- zip3 [0 ..] args (laters live args), refClass (mRep a), gives env after a ])
                            (inOrder env live args)
            MIf bs f -> chain env live bs f
            MLetVal n v b ->
              let after = Set.union live (Set.delete n (free b))
              in Set.union (walk env after v) (walk (Map.insert n (gives env after v) env) live b)
            MCase s bs ->
              let after = Set.unions (live : [ Set.difference (free b) (Set.fromList (map fst (patBinders p))) | (p, b) <- bs ])
              in Set.unions (walk env after s : [ walk (matched env after s p) live b | (p, b) <- bs ])
            _ -> inOrder env live (children e)
    inOrder env live xs = Set.unions (zipWith (walk env) (laters live xs) xs)
    -- what is live after each of several expressions that are evaluated in order
    laters live xs = drop 1 (scanr (\x l -> Set.union (free x) l) live xs)
    chain env live bs f =
      case bs of
        [] -> walk env live f
        (c, b) : rest ->
          let after = Set.unions (live : free b : free f : [ Set.union (free c') (free b') | (c', b') <- rest ])
          in Set.unions [walk env after c, walk env live b, chain env live rest f]
    -- the variables of a pattern: their owner may still be used in the branch, on a path where it is not (S6) they get its counts
    matched env after s p =
      let o = case mNode s of { MLocal n -> owns env n; _ -> gives env after s }
      in bindAll o (patBinders p) env
    -- does the value of the expression come with a count that is the only one its owner had?
    gives :: Map.Map String Bool -> Set.Set String -> MExpr -> Bool
    gives env live e =
      case mNode e of
        MLit _ -> False
        MCtor _ _ _ -> False
        MLocal n -> owns env n && not (Set.member n live)
        MGlobal c -> maybe True ((/= Value) . mdKind) (Map.lookup c byId)
        MAccess r _ _ -> gives env live r
        MCall h args
          | MKernel name _ <- mNode h, kernelResultBorrowed name ->
              -- an element of an owned array may be moved out of it (S6, TAKE), and the array is used again by the update
              case args of
                [_, a] -> gives env Set.empty a
                _ -> True
        MIf bs f -> any (gives env live) (f : map snd bs)
        MCase s bs -> or [ gives (matched env live s p) live b | (p, b) <- bs ]
        MLetVal n v b -> gives (Map.insert n (gives env (Set.union live (Set.delete n (free b))) v) env) live b
        MSeq _ b -> gives env live b
        MTuple xs -> any (gives env live) (filter (refClass . mRep) xs)
        MRecord fs -> any (gives env live) (filter (refClass . mRep) (map snd fs))
        _ -> True
