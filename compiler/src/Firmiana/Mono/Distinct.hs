{-# OPTIONS_GHC -Wall #-}
-- | CS-1 (docs/notes/COMPILE-SPEED.md): `List.nubBy` for elements that have an ordered key. `nubBy` compares each element with every
-- one kept so far; on the compiler's own 21,003 closures that was 25 of the 38 s of C generation of the self-hosted compiler (4 of 56 s of
-- the Haskell one).
module Firmiana.Mono.Distinct
  ( distinctOn
  )
  where


import qualified Data.Set as Set



-- | the first element of each key, in the order of the list: `List.nubBy (\a b -> key a == key b)`
distinctOn :: Ord k => (a -> k) -> [a] -> [a]
distinctOn key = go Set.empty
  where
    go seen list =
      case list of
        [] -> []
        x : rest ->
          let k = key x
          in if Set.member k seen then go seen rest else x : go (Set.insert k seen) rest
