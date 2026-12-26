-- | PERF-t5a, CS-5: the inline table as one definition sees it.
--
-- A lifted clone of the call cycle of the body that is rewritten is not put in place of a call. Only admitted lifted clones of
-- that one cycle leave the table, so nothing is done for a body outside every cycle, and the table without them is made once for
-- each cycle. A filter over the whole table for every definition was about 9 percent of the compile of a test runner, and a search
-- of all the admitted clones for every definition in a cycle 30 percent of the pass on the compiler itself.
module Firmiana.Mono.InlineScope
  ( Scopes
  , scopes
  , outOfCycle
  )
  where


import qualified Data.List as List
import qualified Data.Map as Map
import qualified Data.Set as Set


-- | the cycle of each clone in one; the definitions and producers without the admitted clones of a cycle, for each cycle that has some
data Scopes k v =
  Scopes (Map.Map k Int) (Map.Map Int (Map.Map k v, Set.Set k))


-- | `adm`: the admitted lifted clones
scopes :: (Ord k) => Map.Map k Int -> Set.Set k -> Map.Map k v -> Set.Set k -> Scopes k v
scopes cycles adm defs prod =
  Scopes cycles (Map.map without owns)
  where
    owns = Map.fromListWith (++) [ (i, [c]) | c <- Set.toList adm, Just i <- [Map.lookup c cycles] ]
    without own = (List.foldl' (flip Map.delete) defs own, List.foldl' (flip Set.delete) prod own)


-- | the definitions and producers without the admitted clones of the call cycle of `me`
outOfCycle :: (Ord k) => Scopes k v -> k -> (Map.Map k v, Set.Set k) -> (Map.Map k v, Set.Set k)
outOfCycle (Scopes cycles tables) me whole =
  case Map.lookup me cycles of
    Nothing -> whole
    Just mine -> Map.findWithDefault whole mine tables
