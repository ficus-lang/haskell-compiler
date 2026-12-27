{-# OPTIONS_GHC -Wall #-}
{-# LANGUAGE PatternGuards #-}
module Firmiana.Mono.Eval.Strings
  ( stringKernel
  , charKernel
  , stringKernelNames
  , charKernelNames
  )
  where


-- Firmiana H22-3 (docs/H22-DESIGN.md section 2.1): the String and Char kernels of the compile time evaluator on its values; what
-- each one computes is Firmiana.Mono.Eval.Text. The ones that call a function are in Firmiana.Mono.Eval.Higher.


import qualified Data.Map.Strict as Map

import qualified Firmiana.Mono.Eval.Text as Text
import Firmiana.Mono.Eval.Value
import Firmiana.Mono.Ir (UnionShape(..))


stringKernelNames :: [String]
stringKernelNames =
  [ "length", "slice", "cons", "append", "join", "split", "words", "lines", "indexes", "indices", "contains", "startsWith"
  , "endsWith", "reverse", "trim", "trimLeft", "trimRight", "toUpper", "toLower", "toInt", "fromInt", "fromList", "uncons" ]


charKernelNames :: [String]
charKernelNames = [ "toUpper", "toLower", "toLocaleUpper" ]


-- | a kernel of String; the unions give Maybe's constructors
stringKernel :: Map.Map String UnionShape -> String -> [Value] -> Either String Value
stringKernel unions op args =
  case (op, args) of
    ("length", [VStr s]) -> Right (VInt (Text.units s))
    ("slice", [VInt a, VInt b, VStr s]) -> str (Text.slice a b s)
    ("cons", [VChar c, VStr s]) -> str (Text.consCode c s)
    ("append", [VStr a, VStr b]) -> str (a ++ b)
    ("join", [VStr sep, VList xs]) | Just pieces <- mapM textOf xs -> str (Text.join sep pieces)
    ("split", [VStr sep, VStr s]) -> strs (Text.split sep s)
    ("words", [VStr s]) -> strs (Text.splitWords s)
    ("lines", [VStr s]) -> strs (Text.splitLines s)
    ("indexes", [VStr sub, VStr s]) -> Right (VList (map VInt (Text.indexes sub s)))
    ("indices", [VStr sub, VStr s]) -> Right (VList (map VInt (Text.indexes sub s)))
    ("contains", [VStr sub, VStr s]) -> bool (Text.contains sub s)
    ("startsWith", [VStr sub, VStr s]) -> bool (Text.startsWith sub s)
    ("endsWith", [VStr sub, VStr s]) -> bool (Text.endsWith sub s)
    ("reverse", [VStr s]) -> str (Text.reverseText s)
    ("trim", [VStr s]) -> str (Text.trimBoth s)
    ("trimLeft", [VStr s]) -> str (Text.trimStart s)
    ("trimRight", [VStr s]) -> str (Text.trimEnd s)
    ("toUpper", [VStr s]) -> cased (Text.upperAscii s)
    ("toLower", [VStr s]) -> cased (Text.lowerAscii s)
    ("toInt", [VStr s]) -> maybeValue unions (fmap VInt (Text.toIntText s))
    ("fromInt", [VInt n]) -> str (show n)
    ("fromList", [VList xs]) | Just cs <- mapM codeOf xs -> str (Text.ofCodes cs)
    ("uncons", [VStr s]) ->
      case Text.codes s of
        [] -> maybeValue unions Nothing
        c : rest -> maybeValue unions (Just (VTuple [VChar c, VStr (Text.ofCodes rest)]))
    _ -> Left ("internal: the kernel elm/core:String." ++ op ++ " got arguments it does not take")
  where
    str s = Right (VStr s)
    strs ss = Right (VList (map VStr ss))
    bool b = Right (VBool b)
    cased m =
      case m of
        Just s -> Right (VStr s)
        Nothing -> Left ("the kernel elm/core:String." ++ op ++ " of a letter outside ASCII (the runtime's case tables)")


textOf :: Value -> Maybe String
textOf v = case v of { VStr s -> Just s; _ -> Nothing }


codeOf :: Value -> Maybe Int
codeOf v = case v of { VChar c -> Just c; _ -> Nothing }


-- | a Maybe with the constructor names of the program
maybeValue :: Map.Map String UnionShape -> Maybe Value -> Either String Value
maybeValue unions m =
  case Map.lookup "elm/core:Maybe.Maybe" unions of
    Nothing -> Left "internal: the program has no Maybe type"
    Just shape ->
      let wanted = case m of { Just x -> [x]; Nothing -> [] }
      in case [ VCtor name tag wanted | (name, tag, fields) <- usCtors shape, length fields == length wanted ] of
           [v] -> Right v
           _ -> Left "internal: the constructors of Maybe"


-- | Char.toUpper, Char.toLower and Char.toLocaleUpper
charKernel :: String -> Int -> Either String Value
charKernel op c =
  case (if op == "toLower" then Text.lowerCode c else Text.upperCode c) of
    Just d -> Right (VChar d)
    Nothing -> Left ("the kernel elm/core:Char." ++ op ++ " of a letter outside ASCII (the runtime's case tables)")
