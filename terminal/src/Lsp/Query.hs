module Lsp.Query
  ( Place(..)
  , spotAt
  , mapLine
  , mapRange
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
    , _docRow :: Int                    -- the row that the doc comment is above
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


-- | the line (from 0) of `to` that is this line of `from`: lines above the first difference keep their number, lines below the
-- last one move with the text. Nothing: an edited line.
mapLine :: [Char] -> [Char] -> Int -> Maybe Int
mapLine from to line =
  if from == to then Just line else
  let
    old = List.lines from
    new = List.lines to
    same a b = length (takeWhile id (zipWith (==) a b))
    above = same old new
    below = min (same (reverse old) (reverse new)) (min (length old) (length new) - above)
  in
  if line < above then Just line
  else if line >= length old - below then Just (line + length new - length old)
  else Nothing


mapRange :: [Char] -> [Char] -> Range -> Maybe Range
mapRange from to (Range sr sc er ec) =
  do  first <- mapLine from to (sr - 1)
      final <- mapLine from to (er - 1)
      return (Range (first + 1) sc (final + 1) ec)


-- | the smallest spot that holds the position (line from 0, offset in UTF-16 from 0)
spotAt :: Index -> Int -> Int -> Maybe (Spot [Char])
spotAt (Index _ source _ found _ _) line units =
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


definitionRange :: [Char] -> [([Char], (Range, Int))] -> Maybe (Range, Int)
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
      | List.isSuffixOf "-}" (trimRight l) -> comment (reverse (List.intercalate "\n" (reverse (l : rest))))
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


-- | the doc comment that ends the text, which is given reversed: comments nest, so the marks are counted back to its opening
comment :: [Char] -> Maybe [Char]
comment reversed =
  case opening 0 [] (dropWhile Char.isSpace reversed) of
    Just ('{' : '-' : '|' : inside) -> Just (trim (take (length inside - 2) inside))
    _ -> Nothing


opening :: Int -> [Char] -> [Char] -> Maybe [Char]
opening depth taken reversed =
  case reversed of
    '}' : '-' : rest -> opening (depth + 1) ('-' : '}' : taken) rest
    '-' : '{' : rest ->
      if depth <= 1
        then Just ('{' : '-' : taken)
        else opening (depth - 1) ('{' : '-' : taken) rest
    c : rest -> opening depth (c : taken) rest
    [] -> Nothing


trim :: [Char] -> [Char]
trim =
  dropWhile Char.isSpace . trimRight


trimRight :: [Char] -> [Char]
trimRight s =
  reverse (dropWhile Char.isSpace (reverse s))



-- | the Markdown of a hover
hoverText :: Maybe [Char] -> [Char] -> Maybe [Char] -> Maybe [Char] -> [Char]
hoverText stale label tipe doc =
  "```elm\n" ++ maybe label id tipe' ++ "\n```"
  ++ maybe "" ("\n\n" ++) doc
  ++ maybe "" (\why -> "\n\n_stale: " ++ why ++ "_") stale
  where
    -- a local or a variable has its type without the name
    tipe' =
      case tipe of
        Just t | (label ++ " :") `List.isPrefixOf` t -> Just t
        Just t -> Just (label ++ " : " ++ t)
        Nothing -> Nothing
