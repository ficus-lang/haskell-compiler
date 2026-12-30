{-# OPTIONS_GHC -Wall #-}
module Firmiana.Mono.CGen.KeepCell
  ( reuseKept
  )
  where


-- Firmiana.Mono.CGen, REUSE-2 slice 2c: the C of a reuse that keeps fields (Firmiana.Mono.Keep):
--
--     fmn_o_ppi *o = (fmn_o_ppi *)tok;
--     if (o != NULL) { the fields that are not kept (and the tag, for another constructor) }
--     else { o = fmn_reuse(NULL, ..), a fresh cell; every field }
--
-- The token's cell has the field classes of the object that is built, so its size class and its number of reference fields stay, and its
-- count is 1. With -DFMN_CHECK the program compares each kept field with its argument.


import Control.Monad (forM, unless)
import Control.Monad.State.Strict (gets, modify')
import qualified Data.List as List
import Firmiana.Mono.Class
import Firmiana.Mono.Keep (headerKept)
import Firmiana.Mono.Layout

import Firmiana.Mono.CGen.Base (G(..), CG, emit, indented, fresh)
import Firmiana.Mono.CGen.Values (sitePre, sitePost, variable)


-- | the object with these field classes, tag and field values, built in the cell of the token (the C variable `t`), whose fields `kept` hold
-- their values already
reuseKept :: String -> [Int] -> [Class] -> String -> [String] -> CG String
reuseKept t kept cs tag vals0 =
  do  o <- fresh "o"
      -- the values stand in both branches: anything but a name or a number goes into a variable
      vals <- forM (zip cs vals0) (\(c, v) -> if '(' `elem` v then variable c v else return v)
      what <- gets gWhat
      modify' (\g -> g { gWhat = "" })
      ms <- sitePre what
      let ty = objType cs
          store (i, v) = mapM_ emit (fieldStores cs i o v)
          fieldsOf = zip [0 :: Int ..] vals
          -- a NaN is not equal to itself
          differs i v = let d = fieldRead (const "") cs i o ++ " != " ++ v in if cs !! i == CF64 then "(" ++ d ++ " && " ++ v ++ " == " ++ v ++ ")" else d
      emit (ty ++ " *" ++ o ++ " = (" ++ ty ++ " *)" ++ t ++ ";")
      emit ("if (" ++ o ++ " != NULL) {")
      indented $
        do  emit "FMN_STAT(fmn_n_reuse_hit++);"
            emit "#ifdef FMN_CHECK"
            emit ("if (" ++ List.intercalate " || " [ differs i v | (i, v) <- fieldsOf, i `elem` kept ] ++ ") { fputs(\"FMN_CHECK: a kept field is wrong\\n\", stderr); abort(); }")
            emit "#endif"
            unless (headerKept `elem` kept) (emit (o ++ "->h.tag = " ++ tag ++ ";"))
            mapM_ store [ x | x@(i, _) <- fieldsOf, i `notElem` kept ]
      emit "} else {"
      indented $
        do  emit (o ++ " = (" ++ ty ++ " *)fmn_reuse(NULL, sizeof(" ++ ty ++ "), " ++ tag ++ ", " ++ show (headRefsOf cs) ++ ");")
            mapM_ emit (spillStores cs o)
            mapM_ store fieldsOf
      emit "}"
      sitePost ms o
      return ("(&" ++ o ++ "->h)")
