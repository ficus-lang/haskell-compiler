{-# OPTIONS_GHC -Wall #-}
{-# LANGUAGE PatternGuards #-}
module Firmiana.Mono.LeafInline
  ( leafInlineEnabled
  , hotLeaves
  , maxLeaf
  , maxDepth
  , maxBudget
  )
  where


-- GG-1 rule 1 (docs/notes/GG-1.md): the small functions that a hot loop calls are written `static inline FMN_ALWAYS_INLINE` (the C
-- generator, Firmiana.Mono.CGen.Functions). GCC stops inlining once a translation unit has grown (--param inline-unit-growth), and the
-- functions of a large program are then called from their loops: Gourdon's query `countAt` (24 to 37% of its cycles) passed its View
-- through the stack and made five calls per query.
--
-- A hot loop is the fast loop F of a stride guard (Firmiana.Mono.StrideGuard; FIRMIANA_NO_STRIDEGUARD=1 turns this rule off too, so the
-- identity gates see none; the loop as it is, which runs when F does not, and the loops of a range guard are left out). A leaf is a
-- function that is no loop, is in no cycle of calls (also through closures: any reference counts), is not the main value, and whose body
-- has at most `maxLeaf` nodes. The leaves are those a hot loop calls, directly or through leaves, at most `maxDepth` deep; each loop takes
-- leaves while their sizes sum to at most `maxBudget`. Only the C text changes: the attribute is empty for TinyC and in the sanitizer
-- builds (runtime/fmn_rt.h), and a C compiler may still make an out-of-line copy (a function whose address is taken).
--
-- FIRMIANA_NO_LEAFINLINE=1 turns it off.


import qualified Data.Graph as Graph
import qualified Data.List as List
import qualified Data.Map.Strict as Map
import qualified Data.Set as Set
import System.Environment (lookupEnv)
import System.IO.Unsafe (unsafePerformIO)

import Firmiana.DevBuild (production)
import Firmiana.Mono.Ir
import Firmiana.Mono.Known (nodeCount)
import Firmiana.Mono.Tail (selfTailCalls)


leafInlineEnabled :: () -> Bool
leafInlineEnabled () =
  production () && leafInlineEnabledEnv


{-# NOINLINE leafInlineEnabledEnv #-}
leafInlineEnabledEnv :: Bool
leafInlineEnabledEnv = unsafePerformIO (fmap (/= Just "1") (lookupEnv "FIRMIANA_NO_LEAFINLINE"))


maxLeaf, maxDepth, maxBudget :: Int
maxLeaf = 48
maxDepth = 6
maxBudget = 240


-- | the leaves of the hot loops. `clones`: all of the program; `hot`: the bodies of the hot loops
hotLeaves :: [MDef] -> Maybe CloneId -> [[MExpr]] -> Set.Set CloneId
hotLeaves clones root hot
  | not (leafInlineEnabled ()) = Set.empty
  | otherwise = Set.unions (map (fst . List.foldl' visit (Set.empty, 0) . calls) hot)
  where
    byId = Map.fromList [ (mdClone d, d) | d <- clones ]
    cyclic = Set.fromList (concat [ cs | Graph.CyclicSCC cs <- Graph.stronglyConnComp
                                           [ (c, c, maybe [] exprRefs (mdBody d)) | d <- clones, let c = mdClone d ] ])
    size d = maybe 0 nodeCount (mdBody d)
    leaf d = mdKind d == Function && Just (mdClone d) /= root && null (selfTailCalls d) && not (Set.member (mdClone d) cyclic)
             && maybe False (const True) (mdBody d) && size d <= maxLeaf
    -- the callees of the bodies, with their depth, in the order of a walk from the loop
    calls bodies = concatMap (callsAt 1) bodies
    callsAt :: Int -> MExpr -> [(CloneId, Int)]
    callsAt k e =
      [ (c, k) | MCall (MExpr _ (MGlobal c)) _ <- [mNode e] ] ++ concatMap (callsAt k) (children e)
    visit (got, used) (c, k) =
      case Map.lookup c byId of
        Just d | leaf d, not (Set.member c got), used + size d <= maxBudget ->
          let inner = if k < maxDepth then maybe [] (callsAt (k + 1)) (mdBody d) else []
          in List.foldl' visit (Set.insert c got, used + size d) inner
        _ -> (got, used)
