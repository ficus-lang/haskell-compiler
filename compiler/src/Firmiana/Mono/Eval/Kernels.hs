{-# OPTIONS_GHC -Wall #-}
{-# LANGUAGE PatternGuards #-}
module Firmiana.Mono.Eval.Kernels
  ( KCtx(..)
  , applyKernel
  , kernelTable
  , orderValue
  , compareValues
  )
  where


-- Firmiana H22-1 (docs/H22-DESIGN.md section 2.1): the kernel table of the compile time evaluator. Every entry copies the
-- RUNTIME's semantics (runtime/fmn_num.h, runtime/fmn_sized.h and the C text of Firmiana.Mono.CGen.Expr), not Haskell's:
--
--   * Int: 64 bit two's complement wrap after each operation (Haskell's Int does the same); `//` by -1 is a negation;
--     `^` with a negative exponent is the truncated integer result (decision L4).
--   * a zero divisor (`//`, `modBy`, `remainderBy` and the sized `//`, `modBy`, `remainderBy`) is STUCK, although the runtime
--     gives 0 there (decision L1; Elm crashes on `modBy 0`): the value is then computed at run time, as today.
--   * `modBy -1` and `remainderBy -1` are 0, as in the runtime (it tests for -1 before the C `%`).
--   * Bitwise is Elm's 32 bit arithmetic (decision L6: operands and result signed 32 bit, shift count & 31,
--     shiftRightZfBy unsigned 32 bit); Bitwise64 the same on 64 bits, count & 63.
--   * the sized integers wrap at their width after each operation (fmn_sized.h's WRAP); Word64 orders, divides and prints
--     as unsigned; shift counts are taken modulo the width.
--   * equality: structural, at a type made only of Int, Char, Bool, (), String, the sized integers, tuples, records, lists and
--     custom types that have no `eq` of their own (and no Float, function, or elm/core container such as Dict, whose `==`
--     is not structural); comparison at Int, Char and tuples and lists of them.
--
--   * Float (H22-3): the exact ones only, Firmiana.Mono.Eval.Real; a zero divisor of `/` is stuck too. String and Char:
--     Firmiana.Mono.Eval.Strings and Higher; Vector: Firmiana.Mono.Eval.Vectors; List: `::`, `List.reverse` and `++`.
--
-- Not in the table, so stuck: `mulRound53` (elm/random's own, which no test can reach), the transcendental Float kernels and `^` at
-- Float (the runtime's fdlibm), String.fromFloat and String.toFloat, Float32, Elm.JsArray and Debug kernels, Debug.todo and
-- Debug.log, externs, effects, Lazy and anything else.


import Data.Bits (complement, popCount, shiftL, shiftR, xor, (.&.), (.|.))
import qualified Data.List as List
import qualified Data.Map.Strict as Map
import qualified Data.Set as Set

import Firmiana.Mono.Class (Key(..), KeyPart(..), MType(..), mtypeText)
import qualified Firmiana.Mono.Eval.Higher as Higher
import qualified Firmiana.Mono.Eval.Real as Real
import qualified Firmiana.Mono.Eval.Strings as Strings
import qualified Firmiana.Mono.Eval.Text as Text
import Firmiana.Mono.Eval.Value
import qualified Firmiana.Mono.Eval.Vectors as Vectors
import Firmiana.Mono.Ir (CloneId, UnionShape(..))
import qualified Firmiana.Mono.Sized as Sized


-- | what the equality kernels need of the program
data KCtx =
  KCtx
    { kcUnions :: Map.Map String UnionShape
    , kcMembers :: Map.Map (String, MType) CloneId
    , kcOwn :: Set.Set (String, String)
    }


-- | the ids of the kernels in the table (the test firmiana-tests/cte checks that each one is evaluated and equals the program)
kernelTable :: [String]
kernelTable =
  [ "elm/core:Basics." ++ n | n <- basicsNames ]
  ++ [ "elm/core:Bitwise." ++ n | n <- bitwiseNames ]
  ++ [ "elm/core:Bitwise64." ++ n | n <- bitwiseNames ]
  ++ [ "elm/core:List.cons", "elm/core:List.reverse", "elm/core:Char.toCode", "elm/core:Char.fromCode" ]
  ++ [ "elm/core:Basics." ++ n | n <- floatNames ++ ["append"] ]
  ++ [ "elm/core:String." ++ n | n <- Strings.stringKernelNames ]
  ++ Higher.higherKernelNames
  ++ [ "elm/core:Char." ++ n | n <- Strings.charKernelNames ]
  ++ [ "elm/core:Vector." ++ n | n <- Vectors.vectorKernelNames ]
  ++ [ Sized.kernelId s op | s <- Sized.allSized, not (Sized.isFloat s), op <- sizedNames ]


basicsNames :: [String]
basicsNames =
  [ "add", "sub", "mul", "idiv", "pow", "negate", "modBy", "remainderBy"
  , "gt", "ge", "lt", "le", "compare", "eq", "neq", "and", "or", "not", "xor" ]


-- | the Float kernels that have a name of their own (`add` and the rest are keyed by the type)
floatNames :: [String]
floatNames = [ "toFloat", "round", "floor", "ceiling", "truncate", "sqrt", "fdiv", "isNaN", "isInfinite", "pi", "e" ]


bitwiseNames :: [String]
bitwiseNames = [ "and", "or", "xor", "complement", "shiftLeftBy", "shiftRightBy", "shiftRightZfBy" ]


sizedNames :: [String]
sizedNames =
  [ "fromInt", "toInt", "add", "sub", "mul", "pow", "neg", "abs", "lt", "le", "gt", "ge", "eq", "neq", "compare", "toString"
  , "idiv", "mod", "rem", "and", "or", "xor", "complement", "shiftLeftBy", "shiftRightBy", "popCount"
  , "countLeadingZeros", "countTrailingZeros" ]


-- | a kernel applied to all its arguments: the value, or why it is stuck
applyKernel :: KCtx -> String -> Key -> [Value] -> Either String Value
applyKernel ctx name key args =
  case List.stripPrefix "elm/core:Vector." name of
    Just op | op `elem` Vectors.vectorKernelNames -> Vectors.vectorKernel compareValues key op args
    _ -> byModule ctx name key args


byModule :: KCtx -> String -> Key -> [Value] -> Either String Value
byModule ctx name key args =
  case Sized.parseKernelId name of
    Just (s, op)
      | Sized.isFloat s -> Left ("the Float32 kernel " ++ name ++ " (H22-3)")
      | otherwise -> sized s op args
    Nothing ->
      case List.stripPrefix "elm/core:Bitwise64." name of
        Just op -> bitwise64 op args
        Nothing ->
          case List.stripPrefix "elm/core:Bitwise." name of
            Just op -> bitwise32 op args
            Nothing ->
              case List.stripPrefix "elm/core:Basics." name of
                Just op -> basics ctx op key args
                Nothing -> other ctx name args


notInTable :: String -> Either String Value
notInTable name
  | name == "elm/core:Debug.todo" = Left "Debug.todo"
  | name == "elm/core:Debug.log" = Left "Debug.log (its output is observable)"
  | List.isPrefixOf "elm/core:Lazy." name = Left ("Lazy (" ++ name ++ ")")
  | any (`List.isPrefixOf` name) effectPrefixes = Left ("an effect (" ++ name ++ ")")
  | List.isPrefixOf "elm/core:String." name || List.isPrefixOf "elm/core:List." name || List.isPrefixOf "elm/core:Vector." name
    || List.isPrefixOf "elm/core:Elm.JsArray." name || List.isPrefixOf "elm/core:Debug." name || List.isPrefixOf "elm/core:Char." name =
      Left ("the kernel " ++ name ++ " is not evaluated")
  | otherwise = Left ("the kernel " ++ name ++ " is not in the table")


effectPrefixes :: [String]
effectPrefixes =
  [ "elm/core:Platform", "elm/core:Task", "elm/core:Process", "elm/core:Concurrent", "elm/core:Elm.Kernel", "elm/core:Scheduler"
  , "elm/core:IO", "elm/time:", "elm/http:", "elm/browser:", "elm/file:", "elm/random:Random.Gen" ]


wrong :: String -> Either String Value
wrong name = Left ("internal: the kernel " ++ name ++ " got arguments it does not take")


-- | Order: LT 0, EQ 1, GT 2 (the C `(... ? 0 : ... ? 1 : 2)`)
orderValue :: Int -> Value
orderValue c
  | c < 0 = VCtor "LT" 0 []
  | c == 0 = VCtor "EQ" 1 []
  | otherwise = VCtor "GT" 2 []



-- BASICS


data Number = NumInt | NumChar | NumFloat | NumOther MType | NumNone


numberOfKey :: Key -> Number
numberOfKey (Key parts) =
  case parts of
    ByType (TyCon "elm/core:Basics.Int" []) : _ -> NumInt
    ByType (TyCon "elm/core:Char.Char" []) : _ -> NumChar
    ByType (TyCon "elm/core:Basics.Float" []) : _ -> NumFloat
    ByType t : _ -> NumOther t
    _ -> NumNone


basics :: KCtx -> String -> Key -> [Value] -> Either String Value
basics ctx op key args =
  case (op, args) of
    ("not", [VBool a]) -> Right (VBool (not a))
    ("xor", [VBool a, VBool b]) -> Right (VBool (a /= b))
    ("and", [VBool a, VBool b]) -> Right (VBool (a && b))
    ("or", [VBool a, VBool b]) -> Right (VBool (a || b))
    ("eq", [a, b]) -> equality ctx key False a b
    ("neq", [a, b]) -> equality ctx key True a b
    ("append", [VStr a, VStr b]) -> Right (VStr (a ++ b))
    ("append", [VList a, VList b]) -> Right (VList (a ++ b))
    _ | op `elem` floatNames -> floatNamed op args
    -- Int only: the specializer gives them the empty key
    _ | op `elem` ["idiv", "modBy", "remainderBy"] -> intOp op args
    _ ->
      case numberOfKey key of
        NumFloat -> floatKeyed op args
        NumInt -> intOp op args
        NumChar -> ordering op args
        NumOther t | op `elem` ["lt", "le", "gt", "ge", "compare"], comparable t -> ordering op args
        NumOther t -> Left ("elm/core:Basics." ++ op ++ " at " ++ mtypeText t ++ " is not in the table")
        NumNone
          | op `elem` ["log", "logBase", "sin", "cos", "tan", "asin", "acos", "atan", "atan2"] ->
              Left ("the Float kernel elm/core:Basics." ++ op ++ " (the runtime's fdlibm: not exact here)")
          | otherwise -> notInTable ("elm/core:Basics." ++ op)


-- | the Float kernels with names of their own
floatNamed :: String -> [Value] -> Either String Value
floatNamed op args =
  case (op, args) of
    ("toFloat", [VInt n]) -> Right (VFloat (Real.ofInt n))
    ("round", [VFloat x]) -> Right (VInt (Real.roundI x))
    ("floor", [VFloat x]) -> Right (VInt (Real.floorI x))
    ("ceiling", [VFloat x]) -> Right (VInt (Real.ceilingI x))
    ("truncate", [VFloat x]) -> Right (VInt (Real.truncateI x))
    ("sqrt", [VFloat x]) -> Right (VFloat (Real.squareRoot x))
    ("fdiv", [VFloat a, VFloat b])
      | Real.eqF b (Real.ofInt 0) -> Left "division by zero (/)"
      | otherwise -> Right (VFloat (Real.divide a b))
    ("isNaN", [VFloat x]) -> Right (VBool (Real.nanF x))
    ("isInfinite", [VFloat x]) -> Right (VBool (Real.infiniteF x))
    ("pi", []) -> Right (VFloat Real.piF)
    ("e", []) -> Right (VFloat Real.eF)
    _ -> wrong ("elm/core:Basics." ++ op)


-- | the kernels of Basics at the Float key
floatKeyed :: String -> [Value] -> Either String Value
floatKeyed op args =
  case (op, args) of
    ("add", [VFloat a, VFloat b]) -> Right (VFloat (Real.add a b))
    ("sub", [VFloat a, VFloat b]) -> Right (VFloat (Real.sub a b))
    ("mul", [VFloat a, VFloat b]) -> Right (VFloat (Real.mul a b))
    ("negate", [VFloat a]) -> Right (VFloat (Real.neg a))
    ("lt", [VFloat a, VFloat b]) -> Right (VBool (Real.ltF a b))
    ("le", [VFloat a, VFloat b]) -> Right (VBool (Real.leF a b))
    ("gt", [VFloat a, VFloat b]) -> Right (VBool (Real.gtF a b))
    ("ge", [VFloat a, VFloat b]) -> Right (VBool (Real.geF a b))
    ("compare", [VFloat a, VFloat b]) -> Right (orderValue (Real.compareF a b))
    _ -> Left ("the Float kernel elm/core:Basics." ++ op ++ " is not in the table")


intOp :: String -> [Value] -> Either String Value
intOp op args =
  case (op, args) of
    ("add", [VInt a, VInt b]) -> Right (VInt (a + b))
    ("sub", [VInt a, VInt b]) -> Right (VInt (a - b))
    ("mul", [VInt a, VInt b]) -> Right (VInt (a * b))
    ("negate", [VInt a]) -> Right (VInt (negate a))
    ("idiv", [VInt a, VInt b])
      | b == 0 -> Left "division by zero (//)"
      | b == -1 -> Right (VInt (negate a))
      | otherwise -> Right (VInt (quot a b))
    ("pow", [VInt b, VInt e]) -> Right (VInt (intPow b e))
    ("modBy", [VInt m, VInt x])
      | m == 0 -> Left "division by zero (modBy 0)"
      | m == -1 -> Right (VInt 0)
      | otherwise -> Right (VInt (mod x m))
    ("remainderBy", [VInt m, VInt x])
      | m == 0 -> Left "division by zero (remainderBy 0)"
      | m == -1 -> Right (VInt 0)
      | otherwise -> Right (VInt (rem x m))
    _ | op `elem` ["lt", "le", "gt", "ge", "compare"] -> ordering op args
    _ -> notInTable ("elm/core:Basics." ++ op)


-- | fmn_ipow: by squaring, wrapping; a negative exponent gives the truncated integer result (decision L4)
intPow :: Int -> Int -> Int
intPow b e
  | e < 0 = if b == 1 then 1 else if b == -1 then (if odd e then -1 else 1) else 0
  | otherwise = powBits b e


-- | b ^ e modulo 2^64, the exponent read as an unsigned 64 bit number (fmn_sz_pow's loop)
powBits :: Int -> Int -> Int
powBits b0 e0 = go b0 e0 1
  where
    go :: Int -> Int -> Int -> Int
    go b e r
      | e == 0 = r
      | e .&. 1 == 1 = go (b * b) (lsr e 1) (r * b)
      | otherwise = go (b * b) (lsr e 1) r


-- | lt le gt ge compare on Int, Char and tuples and lists of them
ordering :: String -> [Value] -> Either String Value
ordering op args =
  case args of
    [a, b] ->
      case compareValues a b of
        Nothing -> Left ("internal: elm/core:Basics." ++ op ++ " on values it cannot order")
        Just c ->
          case op of
            "lt" -> Right (VBool (c < 0))
            "le" -> Right (VBool (c <= 0))
            "gt" -> Right (VBool (c > 0))
            "ge" -> Right (VBool (c >= 0))
            "compare" -> Right (orderValue c)
            _ -> wrong ("elm/core:Basics." ++ op)
    _ -> wrong ("elm/core:Basics." ++ op)


-- | the types whose order the table copies: Int, Char, Float (fmn_f_cmp: a NaN is GT), String (by code point, as the runtime
-- orders its bytes), and tuples and lists of them
comparable :: MType -> Bool
comparable t =
  case t of
    TyCon "elm/core:Basics.Int" [] -> True
    TyCon "elm/core:Char.Char" [] -> True
    TyCon "elm/core:Basics.Float" [] -> True
    TyCon "elm/core:String.String" [] -> True
    TyCon "elm/core:List.List" [a] -> comparable a
    TyTuple ts -> all comparable ts
    _ -> False


compareValues :: Value -> Value -> Maybe Int
compareValues a b =
  case (a, b) of
    (VInt x, VInt y) -> Just (signum3 x y)
    (VChar x, VChar y) -> Just (signum3 x y)
    (VFloat x, VFloat y) -> Just (Real.compareF x y)
    (VStr x, VStr y) -> Just (Text.orderText x y)
    (VTuple xs, VTuple ys) -> lexicographic xs ys
    (VList xs, VList ys) -> lexicographic xs ys
    _ -> Nothing


lexicographic :: [Value] -> [Value] -> Maybe Int
lexicographic xs ys =
  case (xs, ys) of
    ([], []) -> Just 0
    ([], _) -> Just (-1)
    (_, []) -> Just 1
    (x : xs', y : ys') ->
      case compareValues x y of
        Just 0 -> lexicographic xs' ys'
        r -> r


signum3 :: Int -> Int -> Int
signum3 x y = if x < y then -1 else if x > y then 1 else 0



-- EQUALITY


equality :: KCtx -> Key -> Bool -> Value -> Value -> Either String Value
equality ctx key negated a b =
  case key of
    Key [ByType t]
      | structuralType ctx Set.empty t ->
          -- inside another value a NaN may be found equal to itself (the runtime compares identical objects as equal)
          if (hasNaN a || hasNaN b) && not (isFloatType t) then Left "== on a value that holds a NaN" else
          case equalValues a b of
            Just r -> Right (VBool (if negated then not r else r))
            Nothing -> Left "internal: == on values of different shapes"
      | otherwise -> Left ("== at " ++ mtypeText t ++ " is not in the table (a function, a container or an own `eq`)")
    _ -> Left "== at a key without a type"


isFloatType :: MType -> Bool
isFloatType t =
  case t of
    TyCon "elm/core:Basics.Float" [] -> True
    _ -> False


-- | the types on which the C `==` is the structural equality of the values here (Firmiana.Mono.CGen.Compare.eqExpr)
structuralType :: KCtx -> Set.Set String -> MType -> Bool
structuralType ctx seen t =
  case t of
    TyUnit -> True
    TyFun _ _ -> False
    TyTuple ts -> all (structuralType ctx seen) ts
    TyRecord fs -> all (structuralType ctx seen . snd) fs
    TyCon tid targs
      | Map.member ("eq", t) (kcMembers ctx) || Set.member ("eq", tid) (kcOwn ctx) -> False
      | tid `elem` ["elm/core:Basics.Int", "elm/core:Basics.Float", "elm/core:Char.Char", "elm/core:Basics.Bool", "elm/core:String.String"] -> True
      | tid `elem` ["elm/core:List.List", "elm/core:Maybe.Maybe", "elm/core:Result.Result", "elm/core:Basics.Order"] ->
          all (structuralType ctx seen) targs
      | Just s <- Sized.sizedEnabled (kcUnions ctx) tid -> not (Sized.isFloat s)
      | List.isPrefixOf "elm/core:" tid -> False
      | Set.member tid seen -> True
      | otherwise ->
          case Map.lookup tid (kcUnions ctx) of
            Nothing -> False
            Just shape ->
              let seen' = Set.insert tid seen
              in all (\(_, _, fts) -> all (structuralType ctx seen' . substParams targs) fts) (usCtors shape)


-- | the parameters of a field type (`TyCon "#i" []`) replaced by the arguments of the exact type
substParams :: [MType] -> MType -> MType
substParams targs t =
  case t of
    TyCon n [] | Just digits <- List.stripPrefix "#" n, Just i <- readIndex digits, i < length targs -> targs !! i
    TyCon n xs -> TyCon n (map (substParams targs) xs)
    TyFun a b -> TyFun (substParams targs a) (substParams targs b)
    TyRecord fs -> TyRecord [ (k, substParams targs x) | (k, x) <- fs ]
    TyTuple xs -> TyTuple (map (substParams targs) xs)
    TyUnit -> TyUnit


readIndex :: String -> Maybe Int
readIndex ds =
  if not (null ds) && all (`elem` "0123456789") ds
    then Just (List.foldl' (\acc c -> acc * 10 + (fromEnum c - 48)) 0 ds)
    else Nothing


equalValues :: Value -> Value -> Maybe Bool
equalValues a b =
  case (a, b) of
    (VInt x, VInt y) -> Just (x == y)
    (VFloat x, VFloat y) -> Just (Real.eqF x y)
    (VChar x, VChar y) -> Just (x == y)
    (VBool x, VBool y) -> Just (x == y)
    (VUnit, VUnit) -> Just True
    (VStr x, VStr y) -> Just (x == y)
    (VCtor _ t xs, VCtor _ u ys) -> if t /= u then Just False else allEqual xs ys
    (VTuple xs, VTuple ys) -> allEqual xs ys
    (VRecord xs, VRecord ys) -> allEqual (map snd xs) (map snd ys)
    (VList xs, VList ys) -> if length xs /= length ys then Just False else allEqual xs ys
    _ -> Nothing


allEqual :: [Value] -> [Value] -> Maybe Bool
allEqual xs ys =
  case (xs, ys) of
    ([], []) -> Just True
    (x : xs', y : ys') ->
      case equalValues x y of
        Just True -> allEqual xs' ys'
        r -> r
    _ -> Nothing



-- BITWISE


-- | Elm's Bitwise (fmn_bw_*): 32 bit
bitwise32 :: String -> [Value] -> Either String Value
bitwise32 op args =
  case (op, args) of
    ("and", [VInt a, VInt b]) -> Right (VInt (low32 (a .&. b)))
    ("or", [VInt a, VInt b]) -> Right (VInt (low32 (a .|. b)))
    ("xor", [VInt a, VInt b]) -> Right (VInt (low32 (xor a b)))
    ("complement", [VInt a]) -> Right (VInt (low32 (complement a)))
    ("shiftLeftBy", [VInt n, VInt a]) -> Right (VInt (low32 (shiftL a (n .&. 31))))
    ("shiftRightBy", [VInt n, VInt a]) -> Right (VInt (shiftR (low32 a) (n .&. 31)))
    ("shiftRightZfBy", [VInt n, VInt a]) -> Right (VInt (shiftR (a .&. 4294967295) (n .&. 31)))
    _ -> notInTable ("elm/core:Bitwise." ++ op)


-- | Bitwise64 (fmn_bw64_*)
bitwise64 :: String -> [Value] -> Either String Value
bitwise64 op args =
  case (op, args) of
    ("and", [VInt a, VInt b]) -> Right (VInt (a .&. b))
    ("or", [VInt a, VInt b]) -> Right (VInt (a .|. b))
    ("xor", [VInt a, VInt b]) -> Right (VInt (xor a b))
    ("complement", [VInt a]) -> Right (VInt (complement a))
    ("shiftLeftBy", [VInt n, VInt a]) -> Right (VInt (shiftL a (n .&. 63)))
    ("shiftRightBy", [VInt n, VInt a]) -> Right (VInt (shiftR a (n .&. 63)))
    ("shiftRightZfBy", [VInt n, VInt a]) -> Right (VInt (lsr a (n .&. 63)))
    _ -> notInTable ("elm/core:Bitwise64." ++ op)


-- | the signed value of the low 32 bits (fmn_i32)
low32 :: Int -> Int
low32 x =
  let m = x .&. 4294967295
  in if m >= 2147483648 then m - 4294967296 else m


-- | logical shift right by 0 to 63
lsr :: Int -> Int -> Int
lsr a s =
  if s == 0 then a else shiftR a s .&. (shiftL 1 (64 - s) - 1)


-- | the number of bits of a value read as unsigned (0 for 0)
bitLength :: Int -> Int
bitLength x0 = go x0 0
  where
    go :: Int -> Int -> Int
    go x n = if x == 0 then n else go (lsr x 1) (n + 1)


trailingZeros :: Int -> Int
trailingZeros x0 = go x0 0
  where
    go :: Int -> Int -> Int
    go x n = if x .&. 1 == 1 then n else go (lsr x 1) (n + 1)



-- SIZED INTEGERS (fmn_sized.h)


-- | WRAP: the value of the low bits, sign or zero extended
wrapAt :: Sized.Sized -> Int -> Int
wrapAt s x
  | s == Sized.U64 = x
  | Sized.isSigned s =
      let m = x .&. maskOf s
      in if m >= shiftL 1 (Sized.bitsOf s - 1) then m - shiftL 1 (Sized.bitsOf s) else m
  | otherwise = x .&. maskOf s


maskOf :: Sized.Sized -> Int
maskOf s = if Sized.bitsOf s >= 64 then -1 else shiftL 1 (Sized.bitsOf s) - 1


-- | the order of DT: unsigned for Word64, signed for the others (their values are sign or zero extended)
cmpAt :: Sized.Sized -> Int -> Int -> Int
cmpAt s a b =
  if s == Sized.U64 then signum3 (xor a minInt) (xor b minInt) else signum3 a b


minInt :: Int
minInt = negate 9223372036854775807 - 1


-- | unsigned 64 bit division, b /= 0 (Hacker's Delight, divlu by halving)
divU :: Int -> Int -> Int
divU a b
  | b < 0 = if cmpAt Sized.U64 a b < 0 then 0 else 1
  | a >= 0 = quot a b
  | otherwise =
      let q = shiftL (quot (lsr a 1) b) 1
          r = a - q * b
      in if cmpAt Sized.U64 r b >= 0 then q + 1 else q


remU :: Int -> Int -> Int
remU a b = a - divU a b * b


showU64 :: Int -> String
showU64 a =
  if a >= 0 then show a else show (divU a 10) ++ show (remU a 10)


sized :: Sized.Sized -> String -> [Value] -> Either String Value
sized s op args =
  case (op, args) of
    ("fromInt", [VInt n]) -> int (w n)
    ("toInt", [VInt a]) -> int a
    ("add", [VInt a, VInt b]) -> int (w (a + b))
    ("sub", [VInt a, VInt b]) -> int (w (a - b))
    ("mul", [VInt a, VInt b]) -> int (w (a * b))
    ("pow", [VInt a, VInt e])
      | signed && e < 0 -> int (w (if a == 1 then 1 else if a == -1 then (if odd e then -1 else 1) else 0))
      | otherwise -> int (w (powBits a e))
    ("neg", [VInt a]) -> int (w (negate a))
    ("abs", [VInt a]) -> int (if signed && a < 0 then w (negate a) else a)
    ("idiv", [VInt a, VInt b])
      | b == 0 -> Left ("division by zero (" ++ name ++ ")")
      | s == Sized.U64 -> int (divU a b)
      | otherwise -> int (w (quot a b))
    ("mod", [VInt m, VInt x])
      | m == 0 -> Left ("division by zero (" ++ name ++ ")")
      | signed && m == -1 -> int 0
      | s == Sized.U64 -> int (remU x m)
      | not signed -> int (w (rem x m))
      | otherwise ->
          let r = rem x m
          in int (if (r > 0 && m < 0) || (r < 0 && m > 0) then w (r + m) else r)
    ("rem", [VInt m, VInt x])
      | m == 0 -> Left ("division by zero (" ++ name ++ ")")
      | signed && m == -1 -> int 0
      | s == Sized.U64 -> int (remU x m)
      | otherwise -> int (w (rem x m))
    ("and", [VInt a, VInt b]) -> int (w (a .&. b))
    ("or", [VInt a, VInt b]) -> int (w (a .|. b))
    ("xor", [VInt a, VInt b]) -> int (w (xor a b))
    ("complement", [VInt a]) -> int (w (complement a))
    ("shiftLeftBy", [VInt n, VInt a]) -> int (w (shiftL a (n .&. (bits - 1))))
    ("shiftRightBy", [VInt n, VInt a]) -> int (if signed then shiftR a (n .&. (bits - 1)) else lsr a (n .&. (bits - 1)))
    ("popCount", [VInt a]) -> int (popCount (a .&. maskOf s))
    ("countLeadingZeros", [VInt a]) ->
      let x = a .&. maskOf s
      in int (if x == 0 then bits else bits - bitLength x)
    ("countTrailingZeros", [VInt a]) ->
      let x = a .&. maskOf s
      in int (if x == 0 then bits else trailingZeros x)
    ("lt", [VInt a, VInt b]) -> bool (cmpAt s a b < 0)
    ("le", [VInt a, VInt b]) -> bool (cmpAt s a b <= 0)
    ("gt", [VInt a, VInt b]) -> bool (cmpAt s a b > 0)
    ("ge", [VInt a, VInt b]) -> bool (cmpAt s a b >= 0)
    ("eq", [VInt a, VInt b]) -> bool (a == b)
    ("neq", [VInt a, VInt b]) -> bool (a /= b)
    ("compare", [VInt a, VInt b]) -> Right (orderValue (cmpAt s a b))
    ("toString", [VInt a]) -> Right (VStr (if s == Sized.U64 then showU64 a else show a))
    _ -> notInTable name
  where
    name = Sized.kernelId s op
    signed = Sized.isSigned s
    bits = Sized.bitsOf s
    w = wrapAt s
    int x = Right (VInt x)
    bool b = Right (VBool b)



-- OTHER KERNELS


other :: KCtx -> String -> [Value] -> Either String Value
other ctx name args =
  case List.stripPrefix "elm/core:String." name of
    Just op | op `elem` Strings.stringKernelNames -> Strings.stringKernel (kcUnions ctx) op args
    _ -> listOrChar name args


listOrChar :: String -> [Value] -> Either String Value
listOrChar name args =
  case (name, args) of
    ("elm/core:List.cons", [x, VList xs]) -> Right (VList (x : xs))
    ("elm/core:List.reverse", [VList xs]) -> Right (VList (reverse xs))
    ("elm/core:Char.toCode", [VChar c]) -> Right (VInt c)
    ("elm/core:Char.toUpper", [VChar c]) -> Strings.charKernel "toUpper" c
    ("elm/core:Char.toLower", [VChar c]) -> Strings.charKernel "toLower" c
    ("elm/core:Char.toLocaleUpper", [VChar c]) -> Strings.charKernel "toLocaleUpper" c
    -- fmn_us_from_code: a surrogate, a negative number or a value above 0x10FFFF gives U+FFFD (decision L9)
    ("elm/core:Char.fromCode", [VInt n]) ->
      Right (VChar (if n < 0 || n > 1114111 || (n >= 55296 && n <= 57343) then 65533 else n))
    _ -> notInTable name
