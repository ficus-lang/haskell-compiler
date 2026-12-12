{-# LANGUAGE LambdaCase #-}
-- | R14 and R16: what a numeric function or `show` becomes at a type. Only tables and small decisions; a Nothing is
-- reported by the caller.
module T5.Numbers (Num'(..), numType, conversion, bigLiteral, bigLiteralFn, arithmetic, showAt) where

import T5.Fic
import T5.Front
import T5.Monads
import T5.Project
import T5.Types


data Num' = NInt | NSized String | NInteger | NFloat
  deriving (Eq)


numType :: Project -> Ty -> Maybe Num'
numType p t = case expand p t of
  u | Just m <- sizedModule p u -> Just (NSized m)
  TyCon c [] | maybe False (\m -> take 3 m == "GHC") (nrMod c) -> case nrOcc c of
    n | n `elem` ["Int", "Int64", "Int#", "Int64#"] -> Just NInt
      | n `elem` ["Double", "Double#"] -> Just NFloat
      | n == "Integer" -> Just NInteger
    _ -> Nothing
  _ -> Nothing


lib :: String -> String -> Exp
lib m n = Var (Ref m (Just m) n)

basics :: String -> Exp
basics n = Var (Ref "Basics" Nothing n)

integer :: String -> Exp
integer = lib "T5.Integer"


-- | `fromIntegral`: the functions to apply, the first one first. All of them work modulo the size of the result, as in Haskell.
conversion :: Num' -> Num' -> Maybe [Exp]
conversion from to
  | from == to = Just []
  | otherwise = case (from, to) of
      (NFloat, _) -> Nothing
      (NSized "Word64", NInteger) -> Just [integer "fromWord64"]
      (NSized "Word64", NFloat) -> Just [lib "T5.Prim" "word64ToFloat"]
      (NInteger, NFloat) -> Just [integer "toFloat"]
      _ -> Just (toInt ++ fromInt)
  where
    toInt = case from of
      NSized m -> [lib m "toInt"]
      NInteger -> [integer "toInt"]
      _ -> []
    fromInt = case to of
      NSized m -> [lib m "fromInt"]
      NInteger -> [integer "fromInt"]
      NFloat -> [basics "toFloat"]
      NInt -> []


-- | A literal at Integer: the type has `fromInt`, so that what fits into an Int is written as it is.
bigLiteral :: Integer -> Exp
bigLiteral n
  | abs n <= 9223372036854775807 = Num (show n)
  | otherwise = App bigLiteralFn [Str (show n)]

bigLiteralFn :: Exp
bigLiteralFn = integer "literal"


-- | A function of two or fewer numbers at a type, with its arguments. Nothing: no form at this type.
arithmetic :: Num' -> String -> [Exp] -> Maybe Exp
arithmetic t f as = case (t, f, as) of
  (NInt, _, [a, Num n]) | positive n -> case f of
    "quot" -> Just (Bin "//" a (Num n))
    "rem" -> Just (App (basics "remainderBy") [Num n, a])
    "mod" -> Just (App (basics "modBy") [Num n, a])
    _ | Just g <- shift "Bitwise64" 64 f n -> Just (App g [Num n, a])
    _ -> int
  (NInt, _, _) -> int
  (NInteger, _, _) | Just g <- lookup f [(".&.", "and"), (".|.", "or"), ("xor", "xor"), ("complement", "complement"), ("shiftL", "shiftL"), ("unsafeShiftL", "shiftL"), ("shiftR", "shiftR"), ("unsafeShiftR", "shiftR")] -> Just (integerFn g)
  (NInteger, _, _) | f `elem` ["div", "mod", "quot", "rem", "divMod", "quotRem", "even", "odd", "negate", "abs"] -> Just (integerFn f)
  (NInteger, "^", _) -> Just (integerFn "pow")
  (NInteger, _, _) -> Nothing
  (NFloat, _, _) -> Nothing
  (NSized m, _, _) | Just b <- lookup f bitwise -> Just (App (lib m b) as)
  (NSized m, _, [a, Num n]) | positive n -> case f of
    _ | f == "quot" || (f == "div" && unsigned m) -> Just (Bin "//" a (Num n))
      | f == "rem" || (f == "mod" && unsigned m) -> Just (App (basics "remainderBy") [Num n, a])
      | f == "mod" -> Just (App (basics "modBy") [Num n, a])
      | Just g <- shift m (width m) f n -> Just (App g [Num n, a])
    _ -> sized m
  (NSized m, _, _) -> sized m
  where
    int | Just b <- lookup f bitwise = Just (App (lib "Bitwise64" b) as)
        | f == "^" = Just (App (lib "T5.Int" "pow") as)
        | Just g <- lookup f shifts = Just (App (lib "T5.Int" g) as)
        | f `elem` ["div", "mod", "quot", "rem", "divMod", "quotRem", "even", "odd", "popCount", "testBit"] = Just (App (lib "T5.Int" f) as)
        | f == "minBound" || f == "maxBound" = Just (lib "T5.Int" f)
        | otherwise = Nothing
    integerFn g = App (integer g) as
    sized m = case (lookup f shifts, as) of
      -- a shift by the width or more gives 0: the function has to look
      (Just g, [a, n]) | unsigned m -> Just (App (lib "T5.Prim" "shiftL") [lib m (if g == "shiftL" then "shiftLeftBy" else "shiftRightBy"), Num (show (width m)), a, n])
      _ | f == "minBound" -> Just (lib m "minValue")
        | f == "maxBound" -> Just (lib m "maxValue")
        | otherwise -> Nothing
    positive n = take 1 n /= "-" && any (/= '0') n || (n == "0" && f `elem` map fst shifts)
    shift m w g n = case lookup g shifts of
      Just s | (read n :: Integer) < w -> Just (lib m (if s == "shiftL" then "shiftLeftBy" else "shiftRightBy"))
      _ -> Nothing


bitwise, shifts :: [(String, String)]
bitwise = [(".&.", "and"), (".|.", "or"), ("xor", "xor"), ("complement", "complement")]
shifts = [("shiftL", "shiftL"), ("unsafeShiftL", "shiftL"), ("shiftR", "shiftR"), ("unsafeShiftR", "shiftR")]


unsigned :: String -> Bool
unsigned m = take 4 m == "Word"


width :: String -> Integer
width = read . dropWhile (`notElem` ['0' .. '9'])


-- | R16: the function that `show` is at a type; with True as it is shown as the argument of a constructor.
showAt :: Project -> (QName -> Maybe Exp) -> Bool -> Ty -> Maybe Exp
showAt p ofProject = go 1
  where
    -- `path` tells the variables of the lambdas apart
    go :: Int -> Bool -> Ty -> Maybe Exp
    go path nested t
      | isStringTy p t || isText (expand p t) = Just (shows' "string")
      | isListTy p t, Just a <- elemTy p t = (\f -> App (shows' "list") [f]) <$> sub 1 False a
      | Just n <- numType p t = Just $ case n of
          NInt | nested -> App (shows' "int") [true]
               | otherwise -> Var (Ref "String" (Just "String") "fromInt")
          NSized "Word64" -> lib "Word64" "toString"
          NSized m | not (unsigned m), nested -> Bin "<<" (App (shows' "int") [true]) (lib m "toInt")
                   | otherwise -> lib m "toString"
          NInteger | nested -> App (shows' "integer") [true]
                   | otherwise -> integer "toString"
          NFloat -> App (shows' "float") [flag]
      | containerOf p t == CMap, Just a <- elemTy p t = (\f g -> App (shows' "dict") [f, g, flag]) <$> sub 1 False (keyTy p t) <*> sub 2 False a
      | containerOf p t == CSet, isCharTy p (maybe (keyTy p t) id (elemTy p t)) = Just (App (shows' "charSet") [flag])
      | containerOf p t == CSet = (\f -> App (shows' "set") [f, flag]) <$> sub 1 False (maybe (keyTy p t) id (elemTy p t))
      | otherwise = case expand p t of
          TyCon c as | maybe True (\m -> take 3 m == "GHC") (nrMod c) -> case (nrOcc c, as) of
            ("Char", []) -> Just (shows' "char")
            ("Bool", []) -> Just (shows' "bool")
            ("Ordering", []) -> Just (shows' "order")
            ("Unit", []) -> Just (shows' "unit")
            ("()", []) -> Just (shows' "unit")
            ("Maybe", [a]) -> (\f -> App (shows' "maybe") [f, flag]) <$> sub 1 True a
            ("Either", [a, b]) -> (\f g -> App (shows' "either") [f, g, flag]) <$> sub 1 True a <*> sub 2 True b
            (n, _) | take 5 n == "Tuple" || take 2 n == "(,", length as >= 2 -> do
              fs <- sequence [ sub i False a | (i, a) <- zip [1 ..] as ]
              pure $ case fs of
                [f, g] -> App (shows' "pair") [f, g]
                [f, g, h] -> App (shows' "triple") [f, g, h]
                _ -> let ls = [ Loc (negate (8000000000000 + path * 16 + i)) "part" | i <- [1 .. length fs] ]
                     in Lam [tupP (map PVar ls)] (App (shows' "tuple") [Lst [ App f [Local l] | (f, l) <- zip fs ls ]])
            _ -> Nothing
          TyCon c [] | Just q <- qname c -> (\f -> App f [flag]) <$> ofProject q
          _ -> Nothing
      where
        sub i = go (path * 17 + i)
        flag = if nested then true else Var (Ref "Basics" Nothing "False")
    isText = \case { TyCon c [] -> nrOcc c == "Text" && take 9 (maybe "" id (nrMod c)) == "Data.Text"; _ -> False }
    shows' = lib "T5.Show"
    true = Var (Ref "Basics" Nothing "True")
