{-# OPTIONS_GHC -Wall #-}
module Ficus.Mono.Spec.DestructShared
  ( sharedTypes
  )
  where


-- Ficus.Mono.Spec (INTEG-13): a variable that two destructuring lets share.
--
--     { w, k } = { w = Box (2 ^ 3) 1, k = 7 }
--     (Box v _) = w                             -- the right hand side is a use of `w`: `Box number`, the variable of `v`
--     ... (\_ -> ( n + k, w, v )) ()            -- v : Float, so that variable is a Float
--
-- COMPAT-fix1 binds the first pattern once per group of uses that agree on their instance of its dead variables.  The use `w`
-- in the right hand side of the second pattern has the type `Box n` where `n` is a dead variable too, the one of `v`; read as it
-- stands it was the default (Int), and a lambda that uses `w` at `Box Float` was another group: two copies, and the second
-- pattern read the Int copy as a Float (a gcc/clang dependent output, ficus-post-28).  Elm has one `n`, decided by the uses of
-- `v`.  So the instance of such a variable is read off the uses of the names of the inner pattern (the same matching as for the
-- outer one), and the use `w` is read with it: one group, the Float copy.


import qualified Data.Map.Strict as Map
import qualified AST.Canonical as Can
import qualified AST.Prim.Name as N
import qualified Reporting.Annotation as A
import Ficus.Mono.Determined (subExprs)
import Type.Readout (TType, matchT)


-- | the variables (of the dead variables of the names that the destructuring lets inside the body bind) with the type that the
-- uses of those names give them. `binders`: the names of a pattern with their types; `useType`: the type of a use.
sharedTypes
  :: (Can.Pattern -> [(N.Name, TType)])
  -> (A.Region -> Can.Expr_ -> Maybe TType)
  -> Can.Expr
  -> Map.Map String TType
sharedTypes binders useType body =
  Map.fromList
    [ (v, u)
    | A.At _ (Can.LetDestruct p _ _) <- subExprs body
    , (name, scheme) <- binders p
    , A.At region e@(Can.VarLocal n) <- subExprs body
    , n == name
    , Just inst <- [useType region e]
    , Right sub <- [matchT scheme inst]
    , (v, u) <- Map.toList sub
    ]
