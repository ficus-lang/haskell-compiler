{-# LANGUAGE OverloadedStrings, QuasiQuotes #-}
module KernelPatterns where

-- Literals of the name types as patterns and as values.

import qualified AST.Prim.Name as N
import qualified AST.Prim.Operator as Op
import qualified String as S


patternLines :: [String]
patternLines =
  [ "operators " ++ concatMap (\s -> show (operator (Op.fromString (S.fromChars s)))) ["+", "++", "", "<|", "|>", "::", "+ ", "\233"]
  , "names " ++ concatMap (\s -> show (named (N.fromString (S.fromChars s)))) ["min", "max", "", "mi", "minn"]
  , "values " ++ Op.toChars plus ++ show (operator plus)
  ]


operator :: Op.Name -> Int
operator op =
  case op of
    "+" -> 1
    "++" -> 2
    "<|" -> 3
    "|>" -> 4
    "::" -> 5
    _ -> 0


named :: N.Name -> Int
named name =
  if name == [N.ascii|min|] then 1 else if name == [N.ascii|max|] then 2 else 0


plus :: Op.Name
plus =
  "+"
