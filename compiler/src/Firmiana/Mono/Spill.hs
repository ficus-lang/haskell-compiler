{-# OPTIONS_GHC -Wall #-}
module Firmiana.Mono.Spill
  ( maxRefs
  , isWide
  , headRefs
  , Ref(..)
  , members
  , paths
  , spills
  )
  where


-- COMPAT-FIX2: heap objects of more than 255 references.
--
-- The header counts the references of an object in 8 bits (`nptr`, runtime/fmn_rt.h), and the generic drop, the copy to another
-- thread and the checks read nothing else. An object with more references (a record of 300 String fields in a list cell, a
-- constructor of 300 arguments, a closure that captures 300 values) keeps the first ones in itself and puts the others into *spill
-- cells*, plain counted objects { header; references } that it refers to by members x0, x1, ... which stand among its own
-- references. So the generic walks need no change, and the generated code reaches a spilled leaf by a longer member path:
-- `p->x0->r[7]` in place of `p->r260`.
--
-- This module alone decides which leaves are spilled. Firmiana.Mono.Layout asks it for the member paths, so every read, store,
-- comparison and match follows; the allocations take the statements of `Layout.spillStores`. The last reference stays in the object
-- itself and is its last reference word: the runtime finds the tail of a list cell there (fmn_list_reverse).
--
-- A spill cell may have more than one holder (fmn_list_reverse copies the words of a shared cell), so the references of a wide object
-- are never taken out of a unique cell: a match on one duplicates the references that it binds and drops the cell (CGen.Values,
-- CGen.SpecTree, CGen.Closures). A wide object is too big for the pools, so it is no reuse token either (Layout.objSizeClass).


maxRefs :: Int
maxRefs = 255


isWide :: Int -> Bool
isWide n = n > maxRefs


-- | the reference words of the object itself, for its header
headRefs :: Int -> Int
headRefs = min maxRefs


-- | the reference members of an object with n reference leaves, in order: a leaf, or a spill cell with its number of references
data Ref
  = Direct Int
  | Spill Int Int


members :: Int -> [Ref]
members n
  | not (isWide n) = map Direct [0 .. n - 1]
  | otherwise = map Direct [0 .. direct - 1] ++ [ Spill k size | (k, size) <- zip [0 ..] (chunks spilled) ] ++ [Direct (n - 1)]
  where
    -- each spill cell takes one word of the object and holds up to maxRefs leaves
    cells = (n - maxRefs + maxRefs - 2) `div` (maxRefs - 1)
    direct = maxRefs - cells - 1
    spilled = n - direct - 1
    chunks m = if m <= maxRefs then [m] else maxRefs : chunks (m - maxRefs)


-- | the member path of each reference leaf
paths :: Int -> [String]
paths n = concatMap path (members n)
  where
    path m =
      case m of
        Direct i -> ["r" ++ show i]
        Spill k size -> [ "x" ++ show k ++ "->r[" ++ show i ++ "]" | i <- [0 .. size - 1] ]


-- | the spill cells: the member's name and the number of references
spills :: Int -> [(String, Int)]
spills n = [ ("x" ++ show k, size) | Spill k size <- members n ]
