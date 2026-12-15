{-# OPTIONS_GHC -Wall #-}
module Ficus.Mono.UnboxBoxedField
  ( bindsStructFromRef
  )
  where

-- T5-E1: a case on a worker call (Ficus.Mono.Unbox, rule 2) whose pattern binds a variable of a struct class (a record, a tuple) to a
-- field that the layout holds as a reference: the field's type is a type variable (`Just r` of `Maybe a`), so the constructor holds the
-- struct boxed. The site took the reference as the struct's first leaf and filled the other leaves with fic_nul0 (a record of a function
-- field, called: a crash; found by the translated compiler's `Terminal.app`, `T5.List.find` over its commands). Such a site keeps the
-- call of the wrapper, which builds the cell and matches it as before.

import Ficus.Mono.Class


-- | the alternatives as (constructor tag, the classes of its pattern variables), and the field classes of a tag in the layout
bindsStructFromRef :: (Int -> Maybe [Class]) -> [(Maybe Int, [Maybe Class])] -> Bool
bindsStructFromRef fieldsOf alts =
  or [ isStruct c && fc == CRef
     | (Just t, vars) <- alts, Just fs <- [fieldsOf t], (Just c, fc) <- zip vars fs ]
  where
    isStruct c = case c of { CStruct _ -> True; _ -> False }
