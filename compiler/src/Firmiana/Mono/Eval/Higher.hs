{-# OPTIONS_GHC -Wall #-}
module Firmiana.Mono.Eval.Higher
  ( higherKernel
  , higherKernelNames
  )
  where


-- Firmiana H22-3 (docs/H22-DESIGN.md section 2.1): the String kernels that call a function (runtime/fmn_ustring.h: map, filter,
-- any, all, foldl, foldr), character by character in the runtime's order. `call` applies a function value of the evaluator.


import qualified Firmiana.Mono.Eval.Text as Text
import Firmiana.Mono.Eval.State (EM, stuck)
import Firmiana.Mono.Eval.Value


higherKernelNames :: [String]
higherKernelNames =
  [ "elm/core:String.map", "elm/core:String.filter", "elm/core:String.any", "elm/core:String.all", "elm/core:String.foldl"
  , "elm/core:String.foldr" ]


higherKernel :: (Value -> [Value] -> EM Value) -> String -> [Value] -> Maybe (EM Value)
higherKernel call name args =
  case (name, args) of
    ("elm/core:String.map", [f, VStr s]) -> Just ((\cs -> VStr (Text.ofCodes cs)) <$> mapped f (Text.codes s))
    ("elm/core:String.filter", [f, VStr s]) -> Just ((\cs -> VStr (Text.ofCodes cs)) <$> kept f (Text.codes s))
    ("elm/core:String.any", [f, VStr s]) -> Just (VBool <$> anyOf f True (Text.codes s))
    ("elm/core:String.all", [f, VStr s]) -> Just ((\b -> VBool (not b)) <$> anyOf f False (Text.codes s))
    ("elm/core:String.foldl", [f, acc, VStr s]) -> Just (folded f acc (Text.codes s))
    ("elm/core:String.foldr", [f, acc, VStr s]) -> Just (folded f acc (reverse (Text.codes s)))
    _ -> Nothing
  where
    mapped f cs =
      case cs of
        [] -> return []
        c : rest ->
          do  v <- call f [VChar c]
              case v of
                VChar d -> (d :) <$> mapped f rest
                _ -> stuck "internal: String.map of a function that gives no Char"
    kept f cs =
      case cs of
        [] -> return []
        c : rest ->
          do  keep <- test f c
              if keep then (c :) <$> kept f rest else kept f rest
    -- whether some character gives `want` (all: whether some gives False), stopping at the first
    anyOf f want cs =
      case cs of
        [] -> return False
        c : rest ->
          do  b <- test f c
              if b == want then return True else anyOf f want rest
    folded f acc cs =
      case cs of
        [] -> return acc
        c : rest ->
          do  acc' <- call f [VChar c, acc]
              folded f acc' rest
    test f c =
      do  v <- call f [VChar c]
          case v of
            VBool b -> return b
            _ -> stuck "internal: a test that gives no Bool"
