{-# OPTIONS_GHC -Wall #-}
{-# LANGUAGE PatternGuards #-}
module Ficus.Mono.Eval.Value
  ( Value(..)
  , Env
  , render
  , renderArg
  , isCell
  )
  where


-- Ficus H22-1 (docs/H22-DESIGN.md section 2.1): the values of the compile time evaluator (Ficus.Mono.Eval).
--
-- A value is what the generated C holds, not what Haskell would compute:
--   * `VInt` is the int64_t of an Int or of any sized integer, normalized as runtime/fic_sized.h normalizes it (sign or zero
--     extended to 64 bits; a Word64 holds its bits, so a value above 2^63 is negative here). Haskell's Int wraps at 64 bits as
--     the runtime's FIC_ADD64 does, and the translated compiler (T5) maps it to Ficus's Int, so no Integer is needed.
--   * Bool is its own value (the specializer writes it as the literal 0 or 1 at class enum, and matches it with a literal
--     pattern); a custom type with nullary constructors only is a `VCtor` without arguments, matched by its tag.
--   * a record is its fields by name, in Mono's order of the fields: by length, then alphabetically (Spec's RRec, the C
--     layout and Debug.toString); a tuple is its components.
--   * a closure is the lifted clone with the environment it was made in (the specializer's lifted lambdas and partial
--     applications read their free variables from the enclosing clone) and the arguments given so far.
-- Strings are held as their characters; H22-3 decides the representation of its String kernels (UTF-16 lengths).


import qualified Data.List as List
import qualified Data.Map.Strict as Map

import Ficus.Mono.Ir (CloneId(..))


type Env = Map.Map String Value


data Value
  = VInt Int
  | VFloat Double
  | VChar Int
  | VBool Bool
  | VUnit
  | VStr String
  | VCtor String Int [Value]           -- constructor name (as Mono writes it), tag, arguments
  | VTuple [Value]
  | VRecord [(String, Value)]          -- by field name, shorter names first, then alphabetically (Mono's order)
  | VList [Value]
  | VClo CloneId Env [Value]           -- the clone, the environment of its creation, the arguments given so far


-- | whether making the value takes a heap cell (the cell budget counts them)
isCell :: Value -> Bool
isCell v =
  case v of
    VCtor _ _ (_ : _) -> True
    VTuple _ -> True
    VRecord _ -> True
    VClo _ _ _ -> True
    _ -> False



-- RENDERING (as Debug.toString: runtime/fic_debug.h and Elm's _Debug_toString)


render :: Value -> String
render v =
  case v of
    VInt n -> show n
    VFloat d -> renderFloat d
    VChar c -> "'" ++ escapeChar c ++ "'"
    VBool b -> if b then "True" else "False"
    VUnit -> "()"
    VStr s -> "\"" ++ concatMap escapeStrChar s ++ "\""
    VCtor name _ args -> concat (unqualified name : map (\a -> ' ' : renderArg a) args)
    VTuple vs -> "(" ++ List.intercalate "," (map render vs) ++ ")"
    VRecord [] -> "{}"
    VRecord fs -> "{ " ++ List.intercalate ", " [ k ++ " = " ++ render x | (k, x) <- fs ] ++ " }"
    VList vs -> "[" ++ List.intercalate "," (map render vs) ++ "]"
    VClo _ _ _ -> "<function>"


-- | the argument of a constructor: in parentheses unless it starts with { ( [ < or " or has no space (fic_sb_wrap_arg)
renderArg :: Value -> String
renderArg v =
  let s = render v
  in case s of
       c : _ | c `elem` "{([<\"" -> s
       _ | ' ' `notElem` s -> s
       _ -> "(" ++ s ++ ")"


unqualified :: String -> String
unqualified name =
  case break (== '.') name of
    (a, []) -> a
    (_, _ : rest) -> unqualified rest


-- | a Float only where the text is certain without JavaScript's shortest digits: integral values below 2^53, NaN and the
-- infinities (H22-3 brings the rest, through the runtime's own algorithm)
renderFloat :: Double -> String
renderFloat d
  | isNaN d = "NaN"
  | isInfinite d = if d > 0 then "Infinity" else "-Infinity"
  | otherwise =
      case integralBelow53 d of
        Just n -> show n
        Nothing -> "<float>"


integralBelow53 :: Double -> Maybe Int
integralBelow53 d =
  let lim = 9007199254740992 :: Int
      n = intOfDouble d
  in if d > negate 9.007199254740992e15 && d < 9.007199254740992e15 && fromIntegral n == d && abs n < lim then Just n else Nothing


-- | the integer part of a Double inside (-2^53, 2^53), by halving (the T5 subset has no conversion from Double to Int)
intOfDouble :: Double -> Int
intOfDouble d =
  if d < 0 then negate (intOfPositive (negate d)) else intOfPositive d


intOfPositive :: Double -> Int
intOfPositive d = go d 4503599627370496 0
  where
    -- the bits from 2^52 down: d < 2^53 here
    go :: Double -> Int -> Int -> Int
    go rest bit acc
      | bit == 0 = acc
      | rest >= fromIntegral bit = go (rest - fromIntegral bit) (div bit 2) (acc + bit)
      | otherwise = go rest (div bit 2) acc


-- the escapes of Elm's addSlashes
escapeCommon :: Int -> Maybe String
escapeCommon c
  | c == 92 = Just "\\\\"
  | c == 10 = Just "\\n"
  | c == 9 = Just "\\t"
  | c == 13 = Just "\\r"
  | c == 11 = Just "\\v"
  | c == 0 = Just "\\0"
  | otherwise = Nothing


escapeChar :: Int -> String
escapeChar c =
  case escapeCommon c of
    Just s -> s
    Nothing -> if c == 39 then "\\'" else [toEnum c]


escapeStrChar :: Char -> String
escapeStrChar ch =
  let c = fromEnum ch
  in case escapeCommon c of
       Just s -> s
       Nothing -> if c == 34 then "\\\"" else [ch]
