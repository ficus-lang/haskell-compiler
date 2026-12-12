-- | Writes lib/T5/CharTable.fic: what GHC's Data.Char knows about each character (R15). Elm's `Char.isUpper`, `isAlpha` and so on
-- only know ASCII, and `Char.toUpper` is JavaScript's.   runghc gen/CharTable.hs > lib/T5/CharTable.fic
module Main (main) where

import Data.Char
import Data.List (intercalate, unfoldr)


main :: IO ()
main = putStr $ unlines $
  [ "module T5.CharTable exposing (classes, lower, upper)"
  , ""
  , "-- Written by gen/CharTable.hs from GHC's base library. Do not edit."
  , ""
  , "import Array exposing (Array)"
  , ""
  , ""
  , "{-| Where the class changes: the code * 16, plus 1 for `isAlpha`, 2 for `isUpper`, 4 for `isLower`, 8 for `isAlphaNum`."
  , "-}"
  , "classes : Array Int"
  , "classes ="
  ] ++ array changes ++
  [ "", ""
  , "{-| `toLower`: first code, last code, step, and what is added to each code."
  , "-}"
  , "lower : Array Int"
  , "lower ="
  ] ++ array (runs toLower) ++
  [ "", ""
  , "{-| `toUpper`"
  , "-}"
  , "upper : Array Int"
  , "upper ="
  ] ++ array (runs toUpper)
  where
    array xs = "    Array.fromList" : zipWith (\p l -> "        " ++ p ++ " " ++ intercalate ", " (map show l)) ("[" : repeat ",") (chunks 12 xs) ++ ["        ]"]
    chunks n = unfoldr (\l -> if null l then Nothing else Just (splitAt n l))


changes :: [Int]
changes = go (-1) [minBound .. maxBound]
  where
    go _ [] = []
    go k (c : cs) | bits c == k = go k cs
                  | otherwise = ord c * 16 + bits c : go (bits c) cs
    bits c = sum [ b | (p, b) <- [(isAlpha, 1), (isUpper, 2), (isLower, 4), (isAlphaNum, 8)], p c ]


runs :: (Char -> Char) -> [Int]
runs f = go [ (ord c, ord (f c) - ord c) | c <- [minBound .. maxBound], f c /= c ]
  where
    go [] = []
    go ((c, d) : rest) = case rest of
      (c', d') : _ | d' == d, c' - c `elem` [1, 2] -> let step = c' - c; (end, more) = follow c step d rest in [c, end, step, d] ++ go more
      _ -> [c, c, 1, d] ++ go rest
    follow end step d ((c, d') : more) | c == end + step, d' == d = follow c step d more
    follow end _ _ more = (end, more)
