{-# OPTIONS_GHC -Wall #-}
module Firmiana.Mono.Eval.Charge
  ( readCost
  )
  where


-- Firmiana H22-3 (docs/notes/H22-3.md): the steps a kernel is charged for what it reads (the other work of a kernel is bounded
-- by the cells it is given). Long strings: bytes / 16. A search for one string in another: the product of their lengths, its
-- worst case. `==`, compare and the sorts: the strings (bytes / 16) and the elements of the lists and vectors compared, and
-- one for each tuple, record and constructor with fields, so that a value which shares its parts many times over is charged
-- for every visit; the walk stops once it passes the budget of a value.
--
-- CTE-COST (docs/notes/CTE-COST.md): a kernel name is a long string with a shared prefix, so the evaluator looks at the arguments
-- before it compares names: here and in `kernel` of Firmiana.Mono.Eval. Arguments that hold nothing to read cost nothing,
-- whatever the kernel.


import qualified Data.Map.Strict as Map

import Firmiana.Mono.Eval.Value


-- | `cap`: the steps of a value (a charge above it is not counted further)
readCost :: Int -> String -> [Value] -> Int
readCost cap name args =
  if all nothingToRead args then 0
  else if name `elem` comparisons then weigh cap args 0 else sum (map argument args) `quot` 16 + search
  where
    nothingToRead a =
      case a of
        VInt _ -> True
        VFloat _ -> True
        VChar _ -> True
        VBool _ -> True
        VUnit -> True
        VCtor _ _ [] -> True
        VClo _ _ _ -> True
        _ -> False
    argument a =
      case a of
        VStr s -> length s
        VList xs | name == "elm/core:String.join" || name == "elm/core:String.fromList" -> sum (map (\x -> case x of { VStr s -> 1 + length s; _ -> 1 }) xs)
        _ -> 0
    search =
      case args of
        [VStr sub, VStr s] | name `elem` searches -> (length s * (length sub `quot` 16)) `quot` 16
        _ -> 0
    searches = map ("elm/core:String." ++) [ "split", "indexes", "indices", "contains" ]
    comparisons =
      map ("elm/core:Basics." ++) [ "eq", "neq", "lt", "le", "gt", "ge", "compare" ]
        ++ [ "elm/core:Vector.sort", "elm/core:Vector.sortPerm" ]


-- | the weight of the values still to visit, added to `acc`
weigh :: Int -> [Value] -> Int -> Int
weigh cap todo acc =
  if acc > cap then acc
  else
    case todo of
      [] -> acc
      v : rest ->
        case v of
          VStr s -> weigh cap rest (acc + length s `quot` 16)
          VList xs -> weigh cap (xs ++ rest) (acc + length xs)
          VVec _ n m -> weigh cap (Map.elems m ++ rest) (acc + n)
          VTuple xs -> weigh cap (xs ++ rest) (acc + 1)
          VRecord fs -> weigh cap (map snd fs ++ rest) (acc + 1)
          VCtor _ _ (x : xs) -> weigh cap (x : xs ++ rest) (acc + 1)
          _ -> weigh cap rest acc
