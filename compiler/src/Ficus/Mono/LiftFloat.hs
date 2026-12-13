{-# OPTIONS_GHC -Wall #-}
module Ficus.Mono.LiftFloat
  ( floatClones
  , hasFloat
  )
  where


-- INTEG-12 / decision rev 775: LIFT-const neither lifts nor shares a constant whose type holds a Float at any depth. A lifted constant that
-- two sites share is one object, and `==` takes the identity shortcut (as Elm's `===`): `[ nan ] == [ nan ]` must be False, as in Elm
-- where each literal is its own list, and `let xs = [ nan ] in xs == xs` stays True.
--
-- The MIR has classes, not types. A value that holds a Float has a node of class f64 (a literal, a call, an access) or of a struct with an f64
-- field somewhere in it, or builds through a clone that has one; a value without any such node holds no number, so cannot hold a NaN
-- (`Nothing : Maybe Float` is lifted as before: nothing in it can differ from another).


import qualified Data.Map.Strict as Map
import qualified Data.Set as Set

import Ficus.Mono.Class
import Ficus.Mono.Ir


-- | the clones whose result, parameters or body mention a Float, or that refer to such a clone (a fixpoint)
floatClones :: [MDef] -> Set.Set CloneId
floatClones defs = grow (Set.fromList [ mdClone d | d <- defs, direct d ])
  where
    direct d = classHas (mdResult d) || any (classHas . snd) (mdParams d) || maybe False (hasFloat Set.empty) (mdBody d)
    refs = Map.fromList [ (mdClone d, maybe [] globals (mdBody d)) | d <- defs ]
    grow s =
      let s' = Set.union s (Set.fromList [ c | (c, rs) <- Map.toList refs, any (`Set.member` s) rs ])
      in if Set.size s' == Set.size s then s else grow s'


-- | the expression has a node of a class that holds a Float, or refers to a clone in `fs`
hasFloat :: Set.Set CloneId -> MExpr -> Bool
hasFloat fs e = classHas (mRep e) || lit || ref || any (hasFloat fs) (children e)
  where
    lit = case mNode e of { MLit (LFloat _) -> True; _ -> False }
    ref = case mNode e of { MGlobal c -> Set.member c fs; _ -> False }


classHas :: Class -> Bool
classHas c =
  case c of
    CF64 -> True
    CStruct fs -> any classHas fs
    _ -> False


globals :: MExpr -> [CloneId]
globals e = (case mNode e of { MGlobal c -> [c]; _ -> [] }) ++ concatMap globals (children e)
