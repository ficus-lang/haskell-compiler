{-# OPTIONS_GHC -Wall #-}
{-# LANGUAGE PatternGuards #-}
module Firmiana.Mono.CGen.CText
  ( constText
  , functionName
  , globalName
  , valueName
  , localName
  , unusedOk
  , unusedOkS
  , boxedClass
  , signature
  , parameters
  , cloneComment
  , abiClass
  , wordSel
  , wordMk
  , literal
  , staticLiteral
  , staticString
  , cString
  , Num'(..)
  , numberOf
  , isNumLit
  , condText
  )
  where


-- Firmiana.Mono.CGen: names and C text helpers: C names, literals, strings, constants, word codes.


import Control.Monad.State.Strict (gets, modify')
import Data.Bits (complement, shiftL, shiftR, xor, (.&.), (.|.))
import Data.Char (isAlphaNum, ord)
import qualified Data.List as List
import qualified Data.Map.Strict as Map
import Firmiana.Mono.Class
import Firmiana.Mono.Ir
import Firmiana.Mono.Layout
import Firmiana.Mono.Print (keyTextIx)

import Firmiana.Mono.CGen.Base (G(..), CG, Info(..), isFunction, localName)
import qualified Firmiana.Mono.CGen.LiteralGuard as LiteralGuard
import qualified Firmiana.Mono.CGen.StableName as StableName



-- | FIX3: a top level value that is a compile time constant (a literal Int, Float or Char, a Bool or other enum constructor, or Int
-- arithmetic and 64 bit bit operations on constants, such as `base = shiftLeftBy limbBits 1`, `mask = base - 1`) has no global
-- variable and no initialiser: every use is the constant itself, which the C compiler folds into shifts, masks and immediates.
-- The result is the C text of the constant.
constText :: Info -> MDef -> Maybe String
constText info d0 | isFunction d0 = Nothing
                  | otherwise = fmap (render (mdResult d0)) (constOf info (40 :: Int) =<< mdBody d0)
  where
    render cls v =
      case v of
        CInt n | cls == CEnum -> show n
               | n == -9223372036854775808 -> "(-INT64_C(9223372036854775807) - 1)"       -- the literal itself would be unsigned
               | otherwise -> "(INT64_C(" ++ show n ++ "))"
        CFlt x -> "(" ++ show x ++ ")"
        CChr c -> "(UINT32_C(" ++ show c ++ "))"


data ConstVal = CInt Integer | CFlt Double | CChr Int


constOf :: Info -> Int -> MExpr -> Maybe ConstVal
constOf info fuel e
  | fuel <= 0 = Nothing
  | otherwise =
      case (mNode e, mRep e) of
        (MLit (LInt n), CI64) -> Just (CInt (wrap n))
        (MLit (LInt n), CEnum) -> Just (CInt n)           -- Bool (0 or 1)
        (MLit (LInt n), CF64) -> Just (CFlt (fromIntegral n))
        (MLit (LFloat x), CF64) | not (isNaN x || isInfinite x) -> Just (CFlt x)
        (MLit (LChar c), CU32) -> Just (CChr c)
        (MCtor _ tag (Key []), CEnum) -> Just (CInt (fromIntegral tag))
        (MGlobal c, cls) | cls `elem` [CI64, CF64, CU32, CEnum], Just d <- Map.lookup c (iClones info), not (isFunction d), mdResult d == cls ->
          constOf info (fuel - 1) =<< mdBody d
        (MCall (MExpr _ (MKernel name key)) args, CI64) | isIntOp name, isBitwise name || isInt key ->
          do  vs <- mapM (intOf . constOf info (fuel - 1)) args
              fmap (CInt . wrap) (apply name vs)
        _ -> Nothing
  where
    isBitwise n = List.isPrefixOf "elm/core:Bitwise64." n
    isInt key = case numberOf key of { NInt -> True; _ -> False }
    intOf (Just (CInt n)) = Just n
    intOf _ = Nothing
    wrap n = let m = n `mod` 18446744073709551616 in if m >= 9223372036854775808 then m - 18446744073709551616 else m
    unsigned n = n `mod` 18446744073709551616
    isIntOp n = n `elem` ["elm/core:Basics.add", "elm/core:Basics.sub", "elm/core:Basics.mul", "elm/core:Basics.negate"
                         , "elm/core:Bitwise64.and", "elm/core:Bitwise64.or", "elm/core:Bitwise64.xor", "elm/core:Bitwise64.complement"
                         , "elm/core:Bitwise64.shiftLeftBy", "elm/core:Bitwise64.shiftRightBy", "elm/core:Bitwise64.shiftRightZfBy"]
    apply name vs =
      case (name, vs) of
        ("elm/core:Basics.add", [a, b]) -> Just (a + b)
        ("elm/core:Basics.sub", [a, b]) -> Just (a - b)
        ("elm/core:Basics.mul", [a, b]) -> Just (a * b)
        ("elm/core:Basics.negate", [a]) -> Just (negate a)
        ("elm/core:Bitwise64.and", [a, b]) -> Just (unsigned a .&. unsigned b)
        ("elm/core:Bitwise64.or", [a, b]) -> Just (unsigned a .|. unsigned b)
        ("elm/core:Bitwise64.xor", [a, b]) -> Just (unsigned a `xor` unsigned b)
        ("elm/core:Bitwise64.complement", [a]) -> Just (complement (unsigned a))
        ("elm/core:Bitwise64.shiftLeftBy", [n, a]) -> Just (unsigned a `shiftL` fromIntegral (n .&. 63))
        ("elm/core:Bitwise64.shiftRightBy", [n, a]) -> Just (wrap a `shiftR` fromIntegral (n .&. 63))
        ("elm/core:Bitwise64.shiftRightZfBy", [n, a]) -> Just (unsigned a `shiftR` fromIntegral (n .&. 63))
        _ -> Nothing


-- NAMES AND TYPES


sanitize :: String -> String
sanitize s =
  let base = reverse (takeWhile (\c -> c /= '.' && c /= ':') (reverse (takeWhile (/= '@') s)))
  in map (\c -> if isAlphaNum c then c else '_') (if null base then "x" else base)


functionName :: MDef -> String
functionName d = let CloneId n = mdClone d in "f" ++ show n ++ "_" ++ sanitize (mdName d)


globalName :: MDef -> String
globalName d = let CloneId n = mdClone d in "g" ++ show n ++ "_" ++ sanitize (mdName d)


valueName :: MDef -> String
valueName d = let CloneId n = mdClone d in "val" ++ show n ++ "_" ++ sanitize (mdName d)


-- | a value of a class that carries no data (the unit, an empty record): a variable of it may never be read, and C would warn
voidClass :: Class -> Bool
voidClass c = case c of { CUnit -> True; CStruct fs -> null fs; _ -> False }


unusedOk :: Class -> String
unusedOk c = if voidClass c then " FMN_UNUSED" else ""


-- | the same for the generic variable helper: only the empty struct (a variable of the unit class is never declared unused there)
unusedOkS :: Class -> String
unusedOkS c = case c of { CStruct [] -> " FMN_UNUSED"; _ -> "" }


boxedClass :: Class -> Class
boxedClass c = case c of { CStruct _ -> CRef; _ -> c }



-- FUNCTIONS


signature :: Info -> MDef -> String
signature info d =
  let params = [ t ++ " " ++ n | (t, n) <- parameters info d ]
  in "static " ++ classType (mdResult d) ++ " " ++ functionName d ++ "(" ++ (if null params then "void" else List.intercalate ", " params) ++ ")"


-- | the C type and name of each parameter, the captured variables first
parameters :: Info -> MDef -> [(String, String)]
parameters info d =
  [ ("fmn_ref", localName t) | Just (t, _) <- [mdToken d] ]     -- REUSE-2 2f: the token is the first one
  ++ [ (classType c, localName n) | (n, c) <- Map.findWithDefault [] (mdClone d) (iCaptured info) ++ mdParams d ]


-- | the comment above each clone: its number, definition and key (STAGE3-PLAN Q1)
cloneComment :: MDef -> String
cloneComment d =
  let CloneId n = mdClone d
  in "/* c" ++ show n ++ " " ++ safe (mdName d) ++ "   key: " ++ safe (keyTextIx (mdVars d) (mdKey d))
     ++ maybe "" (\(CloneId o) -> "   lifted-from: c" ++ show o) (mdLifted d)
     ++ maybe "" (\(_, k) -> "   token: " ++ show k ++ " words") (mdToken d)
     ++ (case [ pn | ((pn, _), Borrowed) <- zip (mdParams d) (paramOwns d) ] of { [] -> ""; ns -> "   borrowed: " ++ unwords (map safe ns) }) ++ " */"
  where
    safe = concatMap (\c -> if c == '*' then "_" else [c])


-- the class a value has in a closure's words (the ABI class): a struct is boxed
abiClass :: Class -> Class
abiClass = boxedClass


wordSel :: Class -> String
wordSel c =
  case abiClass c of
    CI64 -> ".i"
    CF64 -> ".d"
    CU32 -> ".c"
    CEnum -> ".b"
    CUnit -> ".b"
    _ -> ".p"


wordMk :: Class -> String -> String
wordMk c v =
  case abiClass c of
    CI64 -> "fmn_w_i(" ++ v ++ ")"
    CF64 -> "fmn_w_d(" ++ v ++ ")"
    CU32 -> "fmn_w_c(" ++ v ++ ")"
    CEnum -> "fmn_w_b(" ++ v ++ ")"
    CUnit -> "fmn_w_b(" ++ v ++ ")"
    _ -> "fmn_w_p(" ++ v ++ ")"



literal :: Class -> MLit -> CG String
literal cls l =
  case l of
    LInt n -> return (if cls == CF64 then signed (show (fromIntegral n :: Double)) else if cls == CEnum then show n else "INT64_C(" ++ show n ++ ")")
    LFloat x -> return (signed (show x))
    LChar c -> return ("UINT32_C(" ++ show c ++ ")")
    LUnit -> return "0"
    LString s -> staticLiteral s


-- | a negative Float (H22-3: the evaluator makes them; a program's own literals are not negative) in parentheses, so that a `-`
-- before it is no `--`
signed :: String -> String
signed text =
  if take 1 text == "-" then "(" ++ text ++ ")" else text


-- a string literal is a static immortal object (one per text), counted like any other object
staticLiteral :: String -> CG String
staticLiteral str =
  do  known <- gets (Map.lookup str . gStrings)
      name <- case known of
                Just n -> return n
                Nothing ->
                  do  let n = StableName.stringName str
                      modify' (\g -> g { gStrings = Map.insert str n (gStrings g) })
                      return n
      return ("((fmn_ref)&" ++ name ++ ")")


staticString :: String -> String -> String
staticString str name =
  let (lit, n) = cStringWith LiteralGuard.guardPieces str     -- T5-E1: no runtime name in a literal's C text
  -- STR-3: the pointer to the text, its own bytes
  in "static struct { fmn_hdr h; int64_t len; int64_t units; char *data; char bytes[" ++ show (n + 1) ++ "]; } " ++ name
     ++ " = { { FMN_IMMORTAL, FMN_TAG_STRING, 0, 0 }, " ++ show n ++ ", " ++ show (utf16Length str) ++ ", " ++ name ++ ".bytes, \"" ++ lit ++ "\" };"


-- the length that String.length gives: UTF-16 units, two for a character above U+FFFF (STR-2)
utf16Length :: String -> Int
utf16Length =
  sum . map (\c -> if c > '\xFFFF' then 2 else 1)


-- a C string literal body and its length in bytes (UTF-8, octal escapes for anything but printable ASCII)
cString :: String -> (String, Int)
cString =
  cStringWith id


-- | the escaped pieces, one per byte, pass through `pieces` (T5-E1: LiteralGuard)
cStringWith :: ([String] -> [String]) -> String -> (String, Int)
cStringWith pieces s =
  let bytes = concatMap utf8 s
  in (concat (pieces (map esc bytes)), length bytes)
  where
    esc b
      | b == 34 = "\\\""
      | b == 92 = "\\\\"
      | b == 63 = "\\?"
      | b >= 32 && b < 127 = [toEnum b]
      | otherwise = ['\\', octal (b `shiftR` 6), octal (b `shiftR` 3), octal b]
    octal n = toEnum (48 + (n .&. 7))
    utf8 c
      | n < 0x80 = [n]
      | n < 0x800 = [0xC0 + shiftR n 6, 0x80 + (n .&. 0x3F)]
      | n < 0x10000 = [0xE0 + shiftR n 12, 0x80 + (shiftR n 6 .&. 0x3F), 0x80 + (n .&. 0x3F)]
      | otherwise = [0xF0 + shiftR n 18, 0x80 + (shiftR n 12 .&. 0x3F), 0x80 + (shiftR n 6 .&. 0x3F), 0x80 + (n .&. 0x3F)]
      where n = ord c


data Num' = NInt | NFloat | NOther String


numberOf :: Key -> Num'
numberOf (Key parts) =
  case parts of
    ByType (TyCon "elm/core:Basics.Int" []) : _ -> NInt
    ByType (TyCon "elm/core:Basics.Float" []) : _ -> NFloat
    ByType (TyCon "elm/core:Char.Char" []) : _ -> NInt
    ByType t : _ -> NOther (mtypeText t)
    _ -> NOther "?"


isNumLit :: MExpr -> Bool
isNumLit e = case mNode e of { MLit (LInt _) -> True; MLit (LFloat _) -> True; _ -> False }


-- a condition without a redundant outer pair of parentheses (`if ((a == b))` is a warning of clang)
condText :: String -> String
condText s =
  case s of
    '(' : rest | not (null rest), last rest == ')', balanced 1 (init rest) -> init rest
    _ -> s
  where
    -- the opening parenthesis is closed only by the last character: the depth never reaches 0 inside
    balanced :: Int -> String -> Bool
    balanced d str =
      case str of
        [] -> d == 1
        c : cs
          | c == '(' -> balanced (d + 1) cs
          | c == ')' -> d > 1 && balanced (d - 1) cs
          | otherwise -> balanced d cs
