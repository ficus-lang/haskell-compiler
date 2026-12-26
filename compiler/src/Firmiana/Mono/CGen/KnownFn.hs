{-# OPTIONS_GHC -Wall #-}
module Firmiana.Mono.CGen.KnownFn
  ( knownMap
  , closureArgs
  )
  where


-- Firmiana, RT-PERF1 (part 2): `String.map f s` where f is a known function: a clone of type Char -> Char without captures, named right
-- in the call. The call gets the C function of the clone, `fmn_us_map_fn(f12_swap, s)`, a direct call instead of one through the closure.
-- Nothing reads the closure then, so none is made: the Rc pass leaves the clone in the call (`Firmiana.Mono.Rc.Base.staticFn`: a static closure
-- needs no count), the generator makes no value of it, and `closureArgs` keeps it from the clones that get a static closure
-- (`Firmiana.Mono.CGen.Closures.closureClones`), unless something else uses the function as a value.


import qualified Data.Map.Strict as Map

import Firmiana.Mono.CGen.Base (Info(..), isFunction)
import Firmiana.Mono.CGen.CText (functionName)
import Firmiana.Mono.Class
import Firmiana.Mono.Ir


-- | a call of String.map with a known function: the C function, and the string
knownMap :: Info -> String -> [MExpr] -> Maybe (String, MExpr)
knownMap info name args =
  case args of
    [f, s] ->
      if name == "elm/core:String.map"
        then fmap (\fn -> (fn, s)) (charFn info f)
        else Nothing
    _ -> Nothing


-- | the arguments of a kernel call that are evaluated: all, or without the function that `knownMap` calls directly
closureArgs :: Info -> String -> [MExpr] -> [MExpr]
closureArgs info name args =
  case knownMap info name args of
    Just (_, s) -> [s]
    Nothing -> args


-- | the C function of a clone of one parameter of class Char, result Char, and no captured variables
charFn :: Info -> MExpr -> Maybe String
charFn info f =
  case mNode f of
    MGlobal c ->
      case Map.lookup c (iClones info) of
        Just d ->
          if isFunction d && null (Map.findWithDefault [] c (iCaptured info)) && map snd (mdParams d) == [CU32] && mdResult d == CU32
            then Just (functionName d)
            else Nothing
        Nothing -> Nothing
    _ -> Nothing
