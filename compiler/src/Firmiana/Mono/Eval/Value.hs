{-# OPTIONS_GHC -Wall #-}
{-# LANGUAGE PatternGuards #-}
module Firmiana.Mono.Eval.Value
  ( Value(..)
  , Env
  , render
  , renderArg
  , isCell
  , hasNaN
  , smallTree
  )
  where


-- Firmiana H22-1 (docs/H22-DESIGN.md section 2.1): the values of the compile time evaluator (Firmiana.Mono.Eval).
--
-- A value is what the generated C holds, not what Haskell would compute:
--   * `VInt` is the int64_t of an Int or of any sized integer, normalized as runtime/fmn_sized.h normalizes it (sign or zero
--     extended to 64 bits; a Word64 holds its bits, so a value above 2^63 is negative here). Haskell's Int wraps at 64 bits as
--     the runtime's FMN_ADD64 does, and the translated compiler (T5) maps it to Firmiana's Int, so no Integer is needed.
--   * Bool is its own value (the specializer writes it as the literal 0 or 1 at class enum, and matches it with a literal
--     pattern); a custom type with nullary constructors only is a `VCtor` without arguments, matched by its tag.
--   * a record is its fields by name, in Mono's order of the fields: by length, then alphabetically (Spec's RRec, the C
--     layout and Debug.toString); a tuple is its components.
--   * a closure is the lifted clone with the environment it was made in (the specializer's lifted lambdas and partial
--     applications read their free variables from the enclosing clone) and the arguments given so far.
-- Strings are held as their characters (code points); the String kernels count UTF-16 units (Firmiana.Mono.Eval.Text). A Vector
-- is its element key, its length and its elements by index (H22-3, Firmiana.Mono.Eval.Vectors).


import qualified Data.List as List
import qualified Data.Map.Strict as Map

import Firmiana.Mono.Class (Key)
import Firmiana.Mono.Ir (CloneId(..))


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
  | VVec Key Int (Map.Map Int Value)   -- the element key, the length, the elements by index
  | VClo CloneId Env [Value]           -- the clone, the environment of its creation, the arguments given so far


-- | whether making the value takes a heap cell (the cell budget counts them)
isCell :: Value -> Bool
isCell v =
  case v of
    VCtor _ _ (_ : _) -> True
    VTuple _ -> True
    VRecord _ -> True
    VClo _ _ _ -> True
    VVec _ _ _ -> True
    _ -> False


-- | a NaN somewhere in the value (`==` then has the runtime's identity shortcut, and a sort no order)
hasNaN :: Value -> Bool
hasNaN v =
  case v of
    VFloat d -> isNaN d
    VCtor _ _ vs -> any hasNaN vs
    VTuple vs -> any hasNaN vs
    VRecord fs -> any (\(_, x) -> hasNaN x) fs
    VList vs -> any hasNaN vs
    VVec _ _ m -> any hasNaN (Map.elems m)
    _ -> False



-- RENDERING (as Debug.toString: runtime/fmn_debug.h and Elm's _Debug_toString)

-- | whether the value written out as a tree has at most n parts (strings by their length). A shared part counts each time it is met,
-- and the walk stops after n parts.
smallTree :: Int -> Value -> Bool
smallTree n top = go n [top]
  where
    go left todo =
      case todo of
        [] -> True
        v : rest
          | left <= 0 -> False
          | otherwise -> go (left - weight v) (parts v ++ rest)
    weight v = case v of { VStr s -> 1 + length s `quot` 8; _ -> 1 }
    parts v =
      case v of
        VCtor _ _ vs -> vs
        VTuple vs -> vs
        VRecord fs -> map snd fs
        VList vs -> vs
        VVec _ _ m -> Map.elems m
        _ -> []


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
    VVec _ _ m -> "Vector.fromList [" ++ List.intercalate "," (map render (Map.elems m)) ++ "]"


-- | the argument of a constructor: in parentheses unless it starts with { ( [ < or " or has no space (fmn_sb_wrap_arg)
renderArg :: Value -> String
renderArg v =
  let s = render v
  in if take 1 s `elem` ["{", "(", "[", "<", "\""] || ' ' `notElem` s then s else "(" ++ s ++ ")"


unqualified :: String -> String
unqualified name =
  reverse (takeWhile (/= '.') (reverse name))


-- | a Float only where the text is certain without JavaScript's shortest digits: NaN (verify mode compares the bits of the
-- static data; the T5 subset compares no Double, R17)
renderFloat :: Double -> String
renderFloat d =
  if isNaN d then "NaN" else "<float>"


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
