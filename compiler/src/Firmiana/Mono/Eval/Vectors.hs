{-# OPTIONS_GHC -Wall #-}
module Firmiana.Mono.Eval.Vectors
  ( vectorKernel
  , vectorKernelNames
  )
  where


-- Firmiana H22-3 (docs/H22-DESIGN.md section 2.1): the kernels of the flat Vector (runtime/fmn_vector.h and fmn_sort.h). A value is
-- its element key (the exact element type, which every Vector kernel carries), its length and its elements by index. Values do not
-- change, so uniqueness does not matter here; the static vector of a result is never unique (Firmiana.Mono.CGen.StaticVector).
-- Not here: sortWith and sortIdx (with a comparison that is no order, the answer depends on the runtime's sort), the views of
-- Vector.Words and countBits.


import qualified Data.List as List
import qualified Data.Map.Strict as Map

import Firmiana.Mono.Class (Key(..), KeyPart(..), MType(..))
import Firmiana.Mono.Eval.Value


vectorKernelNames :: [String]
vectorKernelNames =
  [ "empty", "withCapacity", "length", "unsafeGet", "unsafeSet", "unsafeSwap", "set", "swap", "push", "slice", "append", "repeat"
  , "fromList", "toList", "sort", "sortPerm" ]


-- | a kernel of Vector; `order` compares two elements as the runtime does (Nothing: it cannot)
vectorKernel :: (Value -> Value -> Maybe Int) -> Key -> String -> [Value] -> Either String Value
vectorKernel order key op args =
  case (op, args) of
    ("empty", []) -> Right (fromElems key [])
    ("withCapacity", [VInt _]) -> Right (fromElems key [])
    ("length", [VVec _ n _]) -> Right (VInt n)
    ("unsafeGet", [VInt i, VVec _ _ m]) -> maybe outside Right (Map.lookup i m)
    ("set", [VInt i, x, VVec k n m]) -> Right (VVec k n (if inside i n then Map.insert i x m else m))
    ("unsafeSet", [VInt i, x, VVec k n m]) -> if inside i n then Right (VVec k n (Map.insert i x m)) else outside
    ("swap", [VInt i, VInt j, VVec k n m]) -> Right (VVec k n (swapped i j m))
    ("unsafeSwap", [VInt i, VInt j, VVec k n m]) -> if inside i n && inside j n then Right (VVec k n (swapped i j m)) else outside
    ("push", [x, VVec k n m]) -> Right (VVec k (n + 1) (Map.insert n x m))
    ("slice", [VInt from, VInt to, VVec k n m]) ->
      let a = sliceIndex from n
          b = max a (sliceIndex to n)
      -- element by element: the cost is the result's, which is what a kernel is charged for
      in Right (fromElems k (concatMap (\j -> maybe [] (\x -> [x]) (Map.lookup j m)) [a .. b - 1]))
    ("append", [VVec k _ m, VVec _ _ m2]) -> Right (fromElems k (Map.elems m ++ Map.elems m2))
    ("repeat", [VInt n, x]) -> Right (fromElems key (replicate (max 0 n) x))
    ("fromList", [VList xs]) -> Right (fromElems key xs)
    ("toList", [VVec _ _ m]) -> Right (VList (Map.elems m))
    ("sort", [VVec k _ m]) -> (\sorted -> fromElems k (map snd sorted)) <$> sortElems (Map.elems m)
    ("sortPerm", [VVec _ _ m]) -> (\sorted -> fromElems intKey (map (\(i, _) -> VInt i) sorted)) <$> sortElems (Map.elems m)
    _ -> Left ("internal: the kernel elm/core:Vector." ++ op ++ " got arguments it does not take")
  where
    inside i n = i >= 0 && i < n
    outside = Left ("the kernel elm/core:Vector." ++ op ++ " with an index out of range")
    swapped i j m =
      case (Map.lookup i m, Map.lookup j m) of
        (Just x, Just y) -> Map.insert j x (Map.insert i y m)
        _ -> m
    -- a stable sort, with the index of each element; a NaN is no order, so the runtime's sort decides then
    sortElems xs =
      if any hasNaN xs then Left "sorting with a NaN"
      else if any (\x -> order x x == Nothing) xs then Left ("the kernel elm/core:Vector." ++ op ++ " on values it cannot order")
      else Right (List.sortBy (\(_, a) (_, b) -> if order a b == Just (-1) then LT else if order a b == Just 0 then EQ else GT)
                    (zip [0 .. length xs - 1] xs))


-- | the index rule of Array.slice (fmn_vector_index)
sliceIndex :: Int -> Int -> Int
sliceIndex i n =
  if i < 0 then max 0 (i + n) else min i n


fromElems :: Key -> [Value] -> Value
fromElems key xs =
  let n = length xs
  in VVec key n (Map.fromDistinctAscList (zip [0 .. n - 1] xs))


intKey :: Key
intKey = Key [ByType (TyCon "elm/core:Basics.Int" [])]
