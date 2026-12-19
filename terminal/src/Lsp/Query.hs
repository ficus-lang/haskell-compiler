module Lsp.Query
  ( Place(..)
  , spotAt
  , column
  , docComment
  , hoverText
  , definitionRange
  )
  where

-- L2: hover and definition from a module's index (Lsp.Index) and, for a name of another module, that module's source and its
-- definitions. Pure; Lsp.Server reads the files.

import qualified Data.List as List
import qualified Data.Char as Char

import Lsp.Index (Index(..), Range(..), Spot(..))


-- | a definition found: the file, the name's range and that file's text
data Place =
  Place
    { _file :: FilePath
    , _range :: Range
    , _text :: [Char]
    }


-- | the column (from 1, in code points) of a UTF-16 offset (from 0) in a line of the text
column :: [Char] -> Int -> Int -> Int
column text line units =
  let
    found =
      case drop line (List.lines text) of
        l : _ -> filter (/= '\r') l
        [] -> ""
    go chars used col =
      case chars of
        c : rest | used < units -> go rest (used + (if Char.ord c >= 0x10000 then 2 else 1)) (col + 1)
        _ -> col + max 0 (units - used)
  in
  go found 0 1


-- | the smallest spot that holds the position (line from 0, offset in UTF-16 from 0)
spotAt :: Index -> Int -> Int -> Maybe (Spot [Char])
spotAt (Index _ source _ found) line units =
  let
    row = line + 1
    col = column source line units
    holds (Spot (Range sr sc er ec) _ _ _) =
      (row > sr || (row == sr && col >= sc)) && (row < er || (row == er && col < ec))
    size (Spot (Range sr sc er ec) _ _ _) =
      (er - sr, ec - sc)
  in
  case List.sortOn size (filter holds found) of
    best : _ -> Just best
    [] -> Nothing


definitionRange :: [Char] -> [([Char], Range)] -> Maybe Range
definitionRange name found =
  lookup name found


-- | the doc comment `{-| ... -}` above the definition that starts at this line (from 1)
docComment :: [Char] -> [Char] -> Int -> Maybe [Char]
docComment source name line =
  let
    above = reverse (take (line - 1) (List.lines (filter (/= '\r') source)))
  in
  upToEnd name above


upToEnd :: [Char] -> [[Char]] -> Maybe [Char]
upToEnd name above =
  case above of
    [] -> Nothing
    l : rest
      | List.isSuffixOf "-}" (trimRight l) -> fromStart [] (l : rest)
      | isAnnotation name l -> upToEnd name rest
      | otherwise -> Nothing


-- | a line of the type annotation: the name at the margin or an indented line
isAnnotation :: [Char] -> [Char] -> Bool
isAnnotation name l =
  case l of
    c : _ | c == ' ' -> not (all (== ' ') l)
    _ ->
      case List.stripPrefix name l of
        Just (c : _) -> c == ' ' || c == ':'
        _ -> False


-- | from the last line of a comment back to the line that opens it
fromStart :: [[Char]] -> [[Char]] -> Maybe [Char]
fromStart taken above =
  case above of
    [] -> Nothing
    l : rest ->
      case breakOn "{-" l of
        Just (_, opened) ->
          case List.stripPrefix "{-|" opened of
            Just first -> Just (tidy (first : taken))
            Nothing -> Nothing
        Nothing -> fromStart (l : taken) rest


breakOn :: [Char] -> [Char] -> Maybe ([Char], [Char])
breakOn mark s =
  if mark `List.isPrefixOf` s
    then Just ([], s)
    else
      case s of
        [] -> Nothing
        c : rest -> fmap (\(before, after) -> (c : before, after)) (breakOn mark rest)


-- | the lines of a comment without its closing mark and the blank lines at both ends
tidy :: [[Char]] -> [Char]
tidy ls =
  let
    closed =
      case reverse ls of
        final : rest -> reverse (dropEnd final : rest)
        [] -> []
    dropEnd l =
      let t = trimRight l in
      take (length t - 2) t
    body = dropWhile blank (reverse (dropWhile blank (reverse closed)))
    blank = all (== ' ')
  in
  trim (List.intercalate "\n" body)


trim :: [Char] -> [Char]
trim =
  dropWhile Char.isSpace . trimRight


trimRight :: [Char] -> [Char]
trimRight s =
  reverse (dropWhile Char.isSpace (reverse s))


-- | the Markdown of a hover
hoverText :: Bool -> [Char] -> Maybe [Char] -> Maybe [Char] -> [Char]
hoverText stale label tipe doc =
  "```elm\n" ++ maybe label id tipe' ++ "\n```"
  ++ maybe "" ("\n\n" ++) doc
  ++ (if stale then "\n\n_stale: the file changed since the last successful check_" else "")
  where
    -- a local or a variable has its type without the name
    tipe' =
      case tipe of
        Just t | (label ++ " :") `List.isPrefixOf` t -> Just t
        Just t -> Just (label ++ " : " ++ t)
        Nothing -> Nothing
