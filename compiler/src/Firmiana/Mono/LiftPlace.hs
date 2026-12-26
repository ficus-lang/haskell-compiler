{-# OPTIONS_GHC -Wall #-}
-- | CS-1 (docs/notes/COMPILE-SPEED.md): where the lifted values of Firmiana.Mono.LiftConst stand among the clones. The order is that of
-- inserting them one by one into the list, without numbering and splitting the list for each of them.
module Firmiana.Mono.LiftPlace
  ( placeAfter
  )
  where


import qualified Data.List as List
import qualified Data.Map.Strict as Map
import qualified Data.Set as Set

import Firmiana.Mono.Ir



-- | `news` in the list `clones`, each right after the last clone of its `reads` that is in the list by then (at the front if none is).
--
-- A place is a path, and the list is in the order of the paths: the i-th clone has [i]; the n-th value put in has the path of the
-- clone it follows and then -n. So it stands before what was put after that clone earlier, and after nothing else that follows it;
-- [-1] is the place before all clones.
placeAfter :: (MDef -> Set.Set CloneId) -> [MDef] -> [MDef] -> [MDef]
placeAfter reads' clones news =
  Map.elems placed
  where
    numbered = zip [0 :: Int ..] clones
    (_, placed) = List.foldl' put (Map.fromList [ (mdClone d, [i]) | (i, d) <- numbered ], Map.fromList [ ([i], d) | (i, d) <- numbered ]) (zip [1 ..] news)
    put (places, out) (n, d) =
      let after = List.foldl' max [-1] [ p | c <- Set.toList (reads' d), Just p <- [Map.lookup c places] ]
          place = after ++ [negate n]
      in (Map.insert (mdClone d) place places, Map.insert place d out)
