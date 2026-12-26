{-# OPTIONS_GHC -Wall #-}
module Firmiana.Mono.Recipe
  ( recipeTypes
  )
  where


-- The types whose values are recipes: one constructor, and it declares a function among its fields (`type Iter s a = Iter s (Maybe Int)
-- (s -> Next a s)`).
--
-- A function that takes such a value apart does so to call the function in it. Firmiana.Mono.Known gets that call direct when it sees both
-- sides, the call that makes the value and the function that takes it: it puts the maker's constructor in place of the parameter, and the
-- function is then known in the loop (Iter fusion, rules K1 and K2 of Firmiana.Mono.KnownIter). Firmiana.Mono.InlineMatch, which runs before,
-- would leave a `case` on the maker's call: the value comes as slots, one cell less, but the function in it is a variable, the loop is not
-- specialised on it, and each element costs closure calls and cells. So InlineMatch leaves these types alone.
--
-- A type with several constructors is not one: there the `case` chooses, and the slots are worth having.


import qualified Data.Map.Strict as Map
import qualified Data.Set as Set

import Firmiana.Mono.Class
import Firmiana.Mono.Ir


recipeTypes :: Map.Map String UnionShape -> Set.Set String
recipeTypes unions = Map.keysSet (Map.filter recipe unions)
  where
    recipe u = case usCtors u of
      [(_, _, fields)] -> any isFunction fields
      _ -> False
    isFunction t = case t of { TyFun _ _ -> True; _ -> False }
