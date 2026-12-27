{-# OPTIONS_GHC -Wall #-}
module Firmiana.Mono.Free
  ( captures
  , patVars
  , patBinders
  , freeVars
  , refClass
  , usedAndBound
  )
  where


-- Firmiana, stage (iv): free variables of Mono expressions, shared by the C generator and the Rc pass.


import qualified Data.Map.Strict as Map

import Firmiana.Mono.Captured (captures, patVars, usedAndBound)
import Firmiana.Mono.Class
import Firmiana.Mono.Ir
import Firmiana.Mono.Layout (nptrOf)


-- | does a value of this class hold counted references (the class is a reference or a struct with a reference component)?
refClass :: Class -> Bool
refClass c = nptrOf [c] > 0


-- | the variables a pattern binds, with their classes
patBinders :: MPat -> [(String, Class)]
patBinders (MPat c n) =
  case n of
    PVar v -> [(v, c)]
    PCtor _ _ ps -> concatMap patBinders ps
    PTuple ps -> concatMap patBinders ps
    PCons a b -> patBinders a ++ patBinders b
    PAlias p v -> (v, c) : patBinders p
    PRecord fs -> [ (v, fc) | (_, v, fc) <- fs ]
    _ -> []


-- | the local variables an expression uses, with their classes: the variables it names, and the captured variables of every lifted
-- clone it refers to (a call of a lifted function passes them, a closure of it stores them). `caps` is the result of `captures`.
freeVars :: Map.Map CloneId [(String, Class)] -> MExpr -> Map.Map String Class
freeVars caps = go
  where
    go e =
      case mNode e of
        MLocal n -> Map.singleton n (mRep e)
        MGlobal c -> Map.fromList (Map.findWithDefault [] c caps)
        MLetVal n v b -> Map.union (go v) (Map.delete n (go b))
        MCase s bs -> Map.unions (go s : [ foldr (Map.delete . fst) (go b) (patBinders p) | (p, b) <- bs ])
        MLam ps b -> foldr (Map.delete . fst) (go b) ps
        _ -> Map.unions (map go (children e))
