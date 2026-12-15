-- | PERF-t5a: the inline table as one definition sees it.
--
-- A lifted clone of the call cycle of the body that is rewritten is not put in place of a call. Only admitted lifted clones of
-- that one cycle leave the table, so they are deleted, and nothing is done for a body outside every cycle. A filter over the
-- whole table gives the same map and set, but in the translated compiler it builds them anew for every definition (about 9
-- percent of the compile of a test runner).
module Ficus.Mono.InlineScope
  ( outOfCycle
  )
  where


import qualified Data.List as List
import qualified Data.Map as Map
import qualified Data.Set as Set


-- | the definitions and producers without the admitted clones (`adm`) of the call cycle of `me`
outOfCycle :: (Ord k) => Map.Map k Int -> Set.Set k -> k -> Map.Map k v -> Set.Set k -> (Map.Map k v, Set.Set k)
outOfCycle cycles adm me defs prod =
  case Map.lookup me cycles of
    Nothing -> (defs, prod)
    Just mine ->
      let own = [ c | c <- Set.toList adm, Map.lookup c cycles == Just mine ]
      in (List.foldl' (flip Map.delete) defs own, List.foldl' (flip Set.delete) prod own)
