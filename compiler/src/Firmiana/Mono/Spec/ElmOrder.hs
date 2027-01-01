{-# OPTIONS_GHC -Wall #-}
module Firmiana.Mono.Spec.ElmOrder
  ( elmRefs
  )
  where


-- Firmiana ONCE-1 (docs/notes/COMPAT-ONCE.md section 5): the order in which Elm starts the top level values.
--
-- Generate.JavaScript walks from `main` depth first and puts a definition after everything it refers to, also what it refers to inside
-- a function. The references of a definition are a `Set Opt.Global`, visited in ascending order: by the name, then the module, then the
-- package, each in the order of Elm's `Name` (FieldOrder.nameOrder: shorter names first, then by bytes). (Spec.Keys
-- `ordered` is the same walk, but takes the references as they stand in the body.) Only a `Debug.log` makes the order visible,
-- so only a program in which two values can print at the start takes this order; every other one keeps its own, and its C text.
--
-- A lambda or local function is a clone of its own here and a part of the definition around it in Elm: what it refers to counts as
-- referred to by that definition. So do the values that Firmiana.Mono.WrapperMain makes of the `let`s of `main` (`main$x`), which Elm
-- evaluates with `main`: after all others, in the order they were made, also those that nothing uses (`let _ = Debug.log ..` around
-- the worker).


import qualified Data.List as List
import qualified Data.Map.Strict as Map
import qualified Data.Set as Set

import Firmiana.Mono.Class (Key(..))
import Firmiana.Mono.Ir
import Firmiana.Mono.Once (Loggers, floats, logsAtStart)
import Firmiana.Mono.FieldOrder (nameOrder)


-- | the references of a clone in Elm's order; Nothing: the order cannot be seen
elmRefs :: Loggers -> Map.Map CloneId MDef -> CloneId -> Maybe (CloneId -> [CloneId])
elmRefs logs done root
  | null (drop 1 printing) && null lets = Nothing
  | otherwise = Just refs
  where
    printing = [ d | d <- Map.elems done, logsAtStart logs d ]
    lets = [ mdClone d | d <- printing, ofLet d ]
    direct c = maybe [] (maybe [] exprRefs . mdBody) (Map.lookup c done) ++ (if c == root then lets else [])
    inside c = maybe False (\d -> mdLifted d /= Nothing || ofLet d) (Map.lookup c done)
    -- everything first that Elm has as a definition, then the parts in between
    refs c
      | inside c = direct c
      | otherwise =
          let (outer, parts) = reach Set.empty ([], []) (direct c)
          in concatMap (together . snd) (List.sort [ (position r, r) | r <- outer ]) ++ List.sort (filter isLet parts) ++ direct c
    reach _ acc [] = acc
    reach seen acc@(outer, parts) (r : rs)
      | Set.member r seen = reach seen acc rs
      | inside r = reach (Set.insert r seen) (outer, r : parts) (direct r ++ rs)
      | otherwise = reach (Set.insert r seen) (r : outer, parts) rs
    isLet c = maybe False ofLet (Map.lookup c done)
    ofLet d = mdKind d == Value && mdLifted d == Nothing && key d == [] && single (mdName d)
    key d = let Key parts = mdKey d in parts
    -- `main$x`, not `Type$$member`
    single name = case break (== '$') name of { (_, '$' : x : _) -> x /= '$'; _ -> False }
    position c = global (maybe "" mdName (Map.lookup c done))
    -- the instances of one definition start together, the one at Float first (Firmiana.Mono.Once: the first one prints)
    together c = maybe [c] (\d -> map snd (List.sort (Map.findWithDefault [(0, c)] (mdName d) instances))) (Map.lookup c done)
    instances = Map.fromListWith (++) [ (mdName d, [(negate (floats (key d)), mdClone d)]) | d <- printing, mdLifted d == Nothing, key d /= [] ]
    global name =
      let (package, rest) = break (== ':') name
          (end, start) = break (== '.') (reverse (drop 1 rest))
          (author, project) = break (== '/') package
      in map nameOrder [ reverse end, reverse (drop 1 start), author, drop 1 project ]
