module Parse.Recover
  ( Recovery(..)
  , Piece(..)
  , Names(..)
  , recover
  , salvage
  , blank
  , assemble
  , stubFor
  , pieceAt
  , namesOf
  , cut
  )
  where

-- L4 (docs/notes/L4.md): declaration-level recovery around Parse.Module. A module that does not parse is cut at the declaration
-- starts in column 0; each piece is parsed with the header alone. The pieces that fail are replaced by a stub or by blank lines,
-- so every line keeps its number and no region has to be mapped.
--
-- Translated by t5 (L5 reuses it): plain Haskell over lists of lines.

import qualified Data.ByteString as BS
import qualified Data.ByteString.UTF8 as BU
import qualified Data.Char as Char
import qualified Data.List as List
import qualified Data.Map as Map

import qualified AST.Source as Src
import qualified Reporting.Error.Syntax as E


-- | how the caller parses a module (Firmiana.ElmStrict.parse with its flags)
type Parser =
  BS.ByteString -> IO (Either E.Error Src.Module)


-- | lines from 1, `_to` included
data Piece =
  Piece
    { _from :: Int
    , _to :: Int
    , _lines :: [[Char]]
    }


data Recovery =
  Recovery
    { _header :: [[Char]]
    , _pieces :: [Piece]
    , _broken :: [(Piece, E.Error)]       -- the pieces that do not parse, with the error of each
    }


-- | Nothing: the header does not parse, or no piece is to blame
recover :: Parser -> [Char] -> IO (Maybe Recovery)
recover parse source =
  let (header, pieces) = cut source in
  if null pieces
    then return Nothing
    else
      do  headed <- parse (BU.fromString (List.unlines (header ++ [ "zzRecover = 0" ])))
          case headed of
            Left (E.ParseError _) ->
              return Nothing

            Left (E.ElmStrictSyntax _) ->
              return Nothing

            _ ->
              do  broken <- check parse header pieces
                  return (if null broken then Nothing else Just (Recovery header pieces broken))


check :: Parser -> [[Char]] -> [Piece] -> IO [(Piece, E.Error)]
check parse header pieces =
  case pieces of
    [] ->
      return []

    piece : rest ->
      do  result <- parse (alone header piece (_lines piece))
          others <- check parse header rest
          case result of
            Left problem@(E.ParseError _) -> return ((piece, problem) : others)
            Left problem@(E.ElmStrictSyntax _) -> return ((piece, problem) : others)
            _ -> return others               -- other errors are about the module as a whole (ports)


-- | the header, blank lines up to the piece, and the lines in its place
alone :: [[Char]] -> Piece -> [[Char]] -> BS.ByteString
alone header (Piece from _ _) body =
  BU.fromString (List.unlines (header ++ replicate (from - 1 - length header) "" ++ body))


-- | the module with these pieces (by first line) replaced
assemble :: Recovery -> Map.Map Int [[Char]] -> [Char]
assemble (Recovery header pieces _) replaced =
  List.unlines (header ++ concatMap (\p -> Map.findWithDefault (_lines p) (_from p) replaced) pieces)


pieceAt :: Recovery -> Int -> Maybe Piece
pieceAt (Recovery _ pieces _) line =
  List.find (\(Piece from to _) -> from <= line && line <= to) pieces



-- | the recovery of a module and, when the text with its broken pieces stubbed or blanked parses, that text's replaced
-- pieces and module
salvage :: Parser -> [Char] -> IO (Maybe (Recovery, Maybe (Map.Map Int [[Char]], Src.Module)))
salvage parse source =
  do  found <- recover parse source
      case found of
        Nothing ->
          return Nothing

        Just recovery@(Recovery header _ broken) ->
          do  replaced <- stubAll parse header (map fst broken)
              let table = Map.fromList replaced
              result <- parse (BU.fromString (assemble recovery table))
              case result of
                Right modul -> return (Just (recovery, Just (table, modul)))
                Left _ -> return (Just (recovery, Nothing))


stubAll :: Parser -> [[Char]] -> [Piece] -> IO [(Int, [[Char]])]
stubAll parse header pieces =
  case pieces of
    [] ->
      return []

    piece : rest ->
      do  stub <- stubFor parse header piece
          others <- stubAll parse header rest
          return ((_from piece, maybe (blank piece) id stub) : others)


blank :: Piece -> [[Char]]
blank (Piece _ _ body) =
  map (const "") body



-- STUBS


-- | lines that stand for a piece: as many as it has, and they parse. Nothing: only blank lines do.
stubFor :: Parser -> [[Char]] -> Piece -> IO (Maybe [[Char]])
stubFor parse header piece =
  firstParsing parse header piece (stubs piece)


firstParsing :: Parser -> [[Char]] -> Piece -> [[[Char]]] -> IO (Maybe [[Char]])
firstParsing parse header piece candidates =
  case candidates of
    [] ->
      return Nothing

    body : rest ->
      do  result <- parse (alone header piece body)
          case result of
            Left (E.ParseError _) -> firstParsing parse header piece rest
            Left (E.ElmStrictSyntax _) -> firstParsing parse header piece rest
            _ -> return (Just body)


-- | a value: its annotation and a definition that never ends, or the definition alone; a custom type: its first lines that
-- parse (the constructors and members above the mistake), or a type with no known constructor. A type alias and a port have
-- no stub.
stubs :: Piece -> [[[Char]]]
stubs (Piece _ _ body) =
  let
    size = length body
    pad lines_ = take size (lines_ ++ replicate size "")
    (before, code) = break isCodeStart body
  in
  case code of
    [] ->
      []

    first : more ->
      case words_ first of
        "type" : "alias" : _ -> []
        "type" : name : rest ->
          [ pad (before ++ firstLines (length code) count code) | count <- [ length code - 1, length code - 2 .. 1 ] ]
          ++ [ pad (before ++ [ "type " ++ List.unwords (name : takeWhile (/= "=") rest) ++ " = ZzStub" ++ name ]) ]

        "port" : _ -> []
        "extern" : _ -> []
        "infix" : _ -> []
        name : _ ->
          let
            definition = name ++ " = let zzStub () = zzStub () in zzStub ()"
            (annotation, _) = break (startsWithName name) more
            annotated =
              if isAnnotation name (first : annotation)
                then [ pad (before ++ first : annotation ++ [ definition ]) ]
                else []
          in
          -- with no line left for the definition, `pad` drops it and that candidate does not parse
          annotated ++ [ pad (before ++ [ definition ]) ]

        [] ->
          []



-- | the first `count` lines of a type; a `where` member whose annotation is the last of them gets a definition on the next
firstLines :: Int -> Int -> [[Char]] -> [[Char]]
firstLines size count code =
  let
    kept = take count code
    line = concat (take 1 (reverse kept))
    (indent, rest) = span Char.isSpace line
    name = concat (take 1 (words_ rest))
    member = count < size && not (null indent) && isLowerName name && isAnnotation name [ rest ]
  in
  if member
    then kept ++ [ indent ++ name ++ " = let zzStub () = zzStub () in zzStub ()" ]
    else kept



-- NAMES


-- | what a piece defines
data Names =
  Names
    { _values :: [[Char]]
    , _types :: [[Char]]
    , _ctors :: [[Char]]
    }


namesOf :: Piece -> Names
namesOf (Piece _ _ body) =
  case dropWhile (not . isCodeStart) body of
    [] ->
      Names [] [] []

    code@(first : _) ->
      case words_ first of
        "type" : "alias" : name : _ -> Names [] [ name ] [ name ]
        "type" : name : _ -> Names [] [ name ] (constructors (tokens (List.unlines code)))
        "port" : name : _ -> Names [ name ] [] []
        "extern" : _ ->
          Names (take 1 [ t | t <- drop 1 (tokens first), isLowerName t ]) [] []
        name : _ -> Names [ name ] [] []
        [] -> Names [] [] []


-- | the upper case words that follow `=` or `|`
constructors :: [[Char]] -> [[Char]]
constructors found =
  case found of
    mark : name : rest | (mark == "=" || mark == "|") && isUpperName name ->
      name : constructors rest

    _ : rest ->
      constructors rest

    [] ->
      []


tokens :: [Char] -> [[Char]]
tokens text =
  case text of
    [] ->
      []

    c : rest
      | isNameChar c ->
          let (name, after) = span isNameChar text in name : tokens after
      | c == '=' || c == '|' ->
          [ c ] : tokens rest
      | c == '"' ->
          tokens (drop 1 (dropWhile (/= '"') rest))
      | otherwise ->
          tokens rest


isNameChar :: Char -> Bool
isNameChar c =
  Char.isAlphaNum c || c == '_'


isLowerName :: [Char] -> Bool
isLowerName name =
  case name of
    c : _ -> Char.isLower c
    [] -> False


isUpperName :: [Char] -> Bool
isUpperName name =
  case name of
    c : _ -> Char.isUpper c
    [] -> False


-- | the words of a line, a name ending at the first character that is not part of one
words_ :: [Char] -> [[Char]]
words_ line =
  case List.words line of
    first : rest -> takeWhile isNameChar first : rest
    [] -> []



-- CUT


data Mode
  = Code
  | Comment Int          -- the depth of `{- -}`
  | Long                 -- """
  | Shader               -- [glsl| |]


-- | the mode after a line
scan :: Mode -> [Char] -> Mode
scan mode line =
  case mode of
    Code ->
      case line of
        [] -> Code
        '-' : '-' : _ -> Code
        '{' : '-' : rest -> scan (Comment 1) rest
        '"' : '"' : '"' : rest -> scan Long rest
        '"' : rest -> scan Code (skipQuoted '"' rest)
        '\'' : rest -> scan Code (skipQuoted '\'' rest)
        '[' : 'g' : 'l' : 's' : 'l' : '|' : rest -> scan Shader rest
        _ : rest -> scan Code rest

    Comment depth ->
      case line of
        [] -> mode
        '-' : '}' : rest -> scan (if depth == 1 then Code else Comment (depth - 1)) rest
        '{' : '-' : rest -> scan (Comment (depth + 1)) rest
        _ : rest -> scan mode rest

    Long ->
      case line of
        [] -> Long
        '\\' : _ : rest -> scan Long rest
        '"' : '"' : '"' : rest -> scan Code rest
        _ : rest -> scan Long rest

    Shader ->
      case line of
        [] -> Shader
        '|' : ']' : rest -> scan Code rest
        _ : rest -> scan Shader rest


-- | after the closing quote; the end of the line ends an unclosed one
skipQuoted :: Char -> [Char] -> [Char]
skipQuoted quote line =
  case line of
    [] -> []
    '\\' : _ : rest -> skipQuoted quote rest
    c : rest -> if c == quote then rest else skipQuoted quote rest


data Start
  = DocStart
  | CodeStart


-- | the lines where something starts in column 0, outside comments and strings
starts :: Mode -> Int -> [[Char]] -> [(Int, Start, [Char])]
starts mode number rows =
  case rows of
    [] ->
      []

    line : rest ->
      let
        found =
          case mode of
            Code
              | List.isPrefixOf "{-|" line -> [ (number, DocStart, line) ]
              | isCodeStart line -> [ (number, CodeStart, line) ]
            _ -> []
      in
      found ++ starts (scan mode line) (number + 1) rest


-- | a letter in column 0; `where` continues the declaration above it
isCodeStart :: [Char] -> Bool
isCodeStart line =
  case line of
    c : _ -> (Char.isAlpha c || c == '_') && take 1 (words_ line) /= [ "where" ]
    [] -> False


startsWithName :: [Char] -> [Char] -> Bool
startsWithName name line =
  isCodeStart line && take 1 (words_ line) == [ name ]


-- | do the lines of a declaration begin `name :`?
isAnnotation :: [Char] -> [[Char]] -> Bool
isAnnotation name rows =
  case dropWhile Char.isSpace (drop (length name) (List.unlines rows)) of
    ':' : ':' : _ -> False
    ':' : _ -> True
    _ -> False


isHeaderLine :: [Char] -> Bool
isHeaderLine line =
  case words_ line of
    "module" : _ -> True
    "import" : _ -> True
    "infix" : _ -> True
    "effect" : "module" : _ -> True
    "port" : "module" : _ -> True
    _ -> False


isModuleLine :: [Char] -> Bool
isModuleLine line =
  isHeaderLine line && take 1 (words_ line) /= [ "import" ] && take 1 (words_ line) /= [ "infix" ]


-- | the first line of the declarations: after the header lines and the doc comment of the module
firstDecl :: Bool -> [(Int, Start, [Char])] -> Maybe Int
firstDecl afterModule found =
  case found of
    [] ->
      Nothing

    (number, start, line) : rest ->
      case start of
        CodeStart
          | isHeaderLine line -> firstDecl (isModuleLine line) rest
          | otherwise -> Just number

        DocStart
          | afterModule -> firstDecl False rest
          | otherwise -> Just number


-- | the first lines of the pieces: a doc comment goes with the code after it, a definition with its annotation
boundaries :: Maybe (Int, [[Char]]) -> Bool -> [(Int, Start, [Char])] -> [[Char]] -> [Int]
boundaries open doc found rows =
  case found of
    [] ->
      []

    (number, DocStart, _) : rest ->
      number : boundaries Nothing True rest rows

    (number, CodeStart, line) : rest ->
      let
        name = concat (take 1 (words_ line))
        joins =
          case open of
            Just (_, annotation) -> startsWithName name (head_ annotation) && isAnnotation name annotation
            Nothing -> False
      in
      if joins
        then boundaries Nothing False rest rows
        else
          let
            upTo =
              case rest of
                (next, _, _) : _ -> next
                [] -> length rows + 1
            own = take (upTo - number) (drop (number - 1) rows)
            next_ = boundaries (Just (number, own)) False rest rows
          in
          if doc then next_ else number : next_


head_ :: [[Char]] -> [Char]
head_ rows =
  concat (take 1 rows)


-- | the header's lines and the pieces
cut :: [Char] -> ([[Char]], [Piece])
cut source =
  let
    rows = List.lines source
    found = starts Code 1 rows
  in
  case firstDecl False found of
    Nothing ->
      (rows, [])

    Just first ->
      let
        later = [ s | s@(number, _, _) <- found, number >= first ]
        froms = boundaries Nothing False later rows
        piece from upTo = Piece from (upTo - 1) (take (upTo - from) (drop (from - 1) rows))
      in
      (take (first - 1) rows, zipWith piece froms (drop 1 froms ++ [ length rows + 1 ]))
