{-# OPTIONS_GHC -Wall #-}
{-# LANGUAGE PatternGuards #-}
module Firmiana.Mono.Reenter
  ( comesBack
  )
  where


-- Can a call made inside a clone come back to the same clone while it runs? (RANGE-3 review, S1; used by Firmiana.Mono.RangeGuard)
--
-- A C function with two loops in it has a larger frame than one with a single loop, whatever the compiler does with the second one: LLVM and
-- the WASM engine give the values of both loops their own places, gcc -O0 and TinyC every variable. When the function can be entered again
-- from inside its loop, each level of that recursion pays for it (17 to 26 % fewer levels). Such a loop calls an unknown function in each
-- turn, so the bounds test is a small part of its time (docs/RANGE-CHECKS-DESIGN.md), and it gets no second loop.
--
-- The answer errs to "yes": a call of a function value may go anywhere.


import qualified Data.List as List
import qualified Data.Map.Strict as Map
import qualified Data.Set as Set

import Firmiana.Mono.Class
import Firmiana.Mono.Ir
import Firmiana.Mono.Kernel (vectorKernelId)
import Firmiana.Mono.Quiet (firstOrderKernel, isDebug)
import Firmiana.Mono.Tail (selfCall, tails)


-- what a body may enter: an unknown function, and these clones
data Enters = Enters Bool (Set.Set CloneId)


-- | (the table is made once for a program: `comesBack program` is shared)
comesBack :: MProgram -> CloneId -> Bool
comesBack program =
  \c -> go c Set.empty (start (Map.lookup c byId))
  where
    byId = Map.fromList [ (mdClone d, d) | d <- mpClones program ]
    members = Set.fromList (Map.elems (mpMembers program))
    enters = Map.map (\d -> maybe (Enters False Set.empty) (entersOf byId members) (mdBody d)) byId
    -- the loop's own jumps are not calls
    start md = case md of { Just d | Just b <- mdBody d -> [ jumpless d b ]; _ -> [] }
    jumpless d e
      | Just args <- selfCall d e = joined (map (entersOf byId members) args)
      | otherwise = let (ts, others) = tails e in
                    if null ts then entersOf byId members e else joined (map (jumpless d) ts ++ map (entersOf byId members) others)
    go _ _ [] = False
    go c seen (Enters unknown cs : rest)
      | unknown || Set.member c cs = True
      | otherwise =
          let new = Set.toList (Set.difference cs seen)
          in go c (Set.union seen cs) (Map.elems (Map.restrictKeys enters (Set.fromList new)) ++ rest)


joined :: [Enters] -> Enters
joined es = Enters (or [ u | Enters u _ <- es ]) (Set.unions [ cs | Enters _ cs <- es ])


entersOf :: Map.Map CloneId MDef -> Set.Set CloneId -> MExpr -> Enters
entersOf byId members = go
  where
    unknown = Enters True Set.empty
    go e =
      case mNode e of
        MGlobal c -> Enters False (Set.singleton c)       -- a value, or a function that something else may call
        MCall (MExpr _ (MGlobal c)) args ->
          joined ([ unknown | maybe True ((< length args) . length . mdParams) (Map.lookup c byId) ] ++ Enters False (Set.singleton c) : map go args)
        MCall (MExpr _ (MKernel k _)) args -> joined (ofKernel k args : map go args)
        MCall (MExpr _ (MCtor _ _ _)) args -> joined (map go args)
        MCall f args -> joined (unknown : go f : map go args)
        _ -> joined (map go (children e))
    ofKernel k args
      | k `elem` [ "elm/core:Basics." ++ n | n <- [ "eq", "neq", "compare", "lt", "gt", "le", "ge" ] ] =
          Enters False (if any (compound . mRep) args then members else Set.empty)        -- the members that `==` and `compare` call inside containers
      | firstOrderKernel k || isDebug k = Enters False Set.empty
      | vectorKernelId "" `List.isPrefixOf` k, k /= vectorKernelId "sortWith", k /= vectorKernelId "sortIdx" = Enters False (if "sort" `List.isInfixOf` k then members else Set.empty)
      | any (compound . mRep) args = unknown                    -- it may call a function that it is given
      | otherwise = Enters False Set.empty
    compound c = case c of { CRef -> True; CStruct _ -> True; _ -> False }
