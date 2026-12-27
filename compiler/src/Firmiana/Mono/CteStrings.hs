{-# OPTIONS_GHC -Wall #-}
module Firmiana.Mono.CteStrings
  ( sourceStrings
  , addedBytes
  )
  where


-- Firmiana H22-3 (docs/notes/H22-3.md): the string bytes a residual would add to the C. A string built at compile time (`++`,
-- join, repeat, slice, ..) becomes a literal of its own, so a value joined from others holds their bytes again; above the
-- limit of Firmiana.Mono.Cte (FIRMIANA_CTE_STRINGS) such a value stays a start up computation. The count is over the whole
-- value and depends on the program and the value alone, not on what was evaluated before. A string that the program writes as a
-- literal costs nothing (the C has one object per text); every other one counts its UTF-8 bytes, once per value.


import qualified Data.List as List
import qualified Data.Map.Strict as Map
import qualified Data.Set as Set

import Firmiana.Mono.Class (Class)
import Firmiana.Mono.Eval.Value (Value(..))
import Firmiana.Mono.Ir


-- | the string literals that the program's expressions write
sourceStrings :: [MDef] -> Set.Set String
sourceStrings clones =
  List.foldl' (\acc d -> maybe acc (literals acc) (mdBody d)) Set.empty clones


literals :: Set.Set String -> MExpr -> Set.Set String
literals acc e =
  case mNode e of
    MLit (LString s) -> Set.insert s acc
    _ -> List.foldl' literals acc (children e)


-- | the UTF-8 bytes of the strings of a value that are not among `source`; `caps`: what each closure's clone captures
addedBytes :: Set.Set String -> Map.Map CloneId [(String, Class)] -> Value -> Int
addedBytes source caps v =
  sum (map utf8Length (Set.toList (newStrings source caps Set.empty v)))


newStrings :: Set.Set String -> Map.Map CloneId [(String, Class)] -> Set.Set String -> Value -> Set.Set String
newStrings source caps acc v =
  case v of
    VStr s -> if Set.member s source then acc else Set.insert s acc
    VCtor _ _ vs -> several vs
    VTuple vs -> several vs
    VRecord fs -> several (map snd fs)
    VList vs -> several vs
    VVec _ _ m -> several (Map.elems m)
    VClo c env _ -> several (concatMap (\(n, _) -> maybe [] (\x -> [x]) (Map.lookup n env)) (Map.findWithDefault [] c caps))
    _ -> acc
  where
    several vs = List.foldl' (newStrings source caps) acc vs


utf8Length :: String -> Int
utf8Length s =
  sum (map (\c -> if c < '\x80' then 1 else if c < '\x800' then 2 else if c < '\x10000' then 3 else 4) s)
