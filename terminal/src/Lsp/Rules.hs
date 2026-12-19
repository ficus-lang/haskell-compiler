{-# LANGUAGE OverloadedStrings #-}
module Lsp.Rules
  ( State
  , initial
  , Message(..)
  , Id(..)
  , Place(..)
  , Action(..)
  , parseMessage
  , parseErrorReply
  , step
  , FileReport(..)
  , Problem(..)
  , Span(..)
  , parseReport
  , crashReport
  , publish
  , symbolsReply
  , uriToPath
  , isSourcePath
  )
  where

-- L1 (docs/notes/LSP-D.md): what `ficus lsp` answers, without any input or output: the messages, the state, the diagnostics made
-- from the child's `--report=json` text, the document symbols. Lsp.Transport frames the messages, Lsp.Server does the rest.
-- Translated by t5 later (the self-hosted twin, L5): plain Haskell.

import qualified Data.ByteString as BS
import qualified Data.ByteString.Builder as B
import qualified Data.ByteString.Lazy as LBS
import qualified Data.ByteString.UTF8 as BU
import qualified Data.Char as Char
import qualified Data.List as List
import qualified Data.Map.Strict as Map
import Data.Word (Word8)

import qualified AST.Prim.Name as N
import qualified AST.Prim.TypeName as T
import qualified AST.Source as Src
import qualified Ficus.ElmStrict as ElmStrict
import qualified Json.Decode as D
import qualified Json.Encode as E
import Json.Encode ((==>))
import qualified Json.String as Json
import qualified Parse.Module as Parse
import qualified Reporting.Annotation as A



-- STATE


data State =
  State
    { _docs :: Map.Map [Char] Doc                -- by URI
    , _published :: Map.Map FilePath [[Char]]    -- by root: the URIs that have diagnostics
    , _shutdown :: Bool
    }


-- | an open document: its text and, for a source file in a project, where it is
data Doc =
  Doc
    { _place :: Maybe Place
    , _text :: [Char]
    }


-- | a source file of a project: both paths canonical
data Place =
  Place
    { _path :: FilePath
    , _root :: FilePath
    }


initial :: State
initial =
  State Map.empty Map.empty False



-- MESSAGES


data Id
  = IdInt Int
  | IdString Json.String


data Message
  = Initialize Id
  | Initialized
  | Shutdown Id
  | Exit
  | DidOpen [Char] [Char]              -- URI, text
  | DidSave [Char] (Maybe [Char])      -- URI, text
  | DidClose [Char]
  | DocumentSymbol Id [Char]
  | UnknownRequest Id [Char]
  | Ignored


-- | Nothing: not JSON, or not a message
parseMessage :: BS.ByteString -> IO (Maybe Message)
parseMessage body =
  do  result <- D.fromByteString messageDecoder (plainNumbers body)
      case result of
        Right message -> return (Just message)
        Left _ -> return Nothing


messageDecoder :: D.Decoder () Message
messageDecoder =
  do  method <- D.maybeField "method" D.jsonString
      ident <- D.maybeField "id" idDecoder
      case method of
        Nothing ->
          return Ignored                 -- a response; this server sends no requests

        Just name ->
          case (unescape name, ident) of
            ("initialize", Just i) -> return (Initialize i)
            ("initialized", _) -> return Initialized
            ("shutdown", Just i) -> return (Shutdown i)
            ("exit", _) -> return Exit
            ("textDocument/didOpen", _) ->
              D.field "params" (D.field "textDocument" (DidOpen <$> D.field "uri" text <*> D.field "text" text))

            ("textDocument/didSave", _) ->
              D.field "params" (DidSave <$> D.field "textDocument" (D.field "uri" text) <*> D.maybeField "text" text)

            ("textDocument/didClose", _) ->
              D.field "params" (D.field "textDocument" (DidClose <$> D.field "uri" text))

            ("textDocument/documentSymbol", Just i) ->
              D.field "params" (D.field "textDocument" (DocumentSymbol i <$> D.field "uri" text))

            (unknown, Just i) ->
              return (UnknownRequest i unknown)

            (_, Nothing) ->
              return Ignored


idDecoder :: D.Decoder () Id
idDecoder =
  D.oneOf [ IdInt <$> D.int, IdString <$> D.jsonString ]


text :: D.Decoder () [Char]
text =
  unescape <$> D.jsonString


-- | the characters of a JSON string (Json.String keeps the escapes). Over the bytes, from backslash to backslash: a document's text
-- is long, and the twin must not copy the rest of a String at every character
unescape :: Json.String -> [Char]
unescape string =
  BU.toString (strictBytes (unescapeFrom mempty (strictBytes (Json.toBuilder string))))


strictBytes :: B.Builder -> BS.ByteString
strictBytes builder =
  LBS.toStrict (B.toLazyByteString builder)


unescapeFrom :: B.Builder -> BS.ByteString -> B.Builder
unescapeFrom done bytes =
  let (plain, rest) = BS.breakSubstring "\\" bytes in
  if BS.length rest < 2
    then done <> B.byteString bytes
    else
      let
        before = done <> B.byteString plain
        letter = BS.index rest 1
        after = BS.drop 2 rest
      in
      if letter == 0x75       -- u
        then unescapeCode before after
        else unescapeFrom (before <> B.word8 (escaped letter)) after


escaped :: Word8 -> Word8
escaped letter =
  case Char.chr (fromIntegral letter) of
    'n' -> 10
    't' -> 9
    'r' -> 13
    'b' -> 8
    'f' -> 12
    _ -> letter


-- | after `\u`: four hex digits, and a second `\uXXXX` for the low half of a surrogate pair
unescapeCode :: B.Builder -> BS.ByteString -> B.Builder
unescapeCode done bytes =
  let
    code = hexAt bytes 0
    rest = BS.drop 4 bytes
    low = if BS.length rest >= 6 && BS.index rest 0 == 0x5C && BS.index rest 1 == 0x75 then hexAt rest 2 else 0
  in
  if code >= 0xD800 && code < 0xDC00 && low >= 0xDC00 && low < 0xE000
    then unescapeFrom (done <> B.charUtf8 (Char.chr (0x10000 + (code - 0xD800) * 0x400 + (low - 0xDC00)))) (BS.drop 6 rest)
    else
      if code >= 0xD800 && code < 0xE000
        then unescapeFrom (done <> B.charUtf8 '\xFFFD') rest
        else unescapeFrom (done <> B.charUtf8 (Char.chr code)) rest


hexAt :: BS.ByteString -> Int -> Int
hexAt bytes from =
  hexValue (map (\i -> Char.chr (fromIntegral (BS.index bytes i))) [ from, from + 1, from + 2, from + 3 ])


hexValue :: [Char] -> Int
hexValue =
  List.foldl' (\n c -> 16 * n + (if isHex c then Char.digitToInt c else 0)) 0


isHex :: Char -> Bool
isHex c =
  elem c ("0123456789abcdefABCDEF" :: [Char])


-- | Json.Decode reads natural numbers only (the compiler's own files have no others); any other number of a message becomes 0, as no
-- message that this server reads has one where it counts
plainNumbers :: BS.ByteString -> BS.ByteString
plainNumbers bytes =
  BS.pack (outside (byteList bytes))


outside :: [Word8] -> [Word8]
outside bytes =
  case bytes of
    [] -> []
    b : rest
      | b == 0x22 -> b : inside rest
      | b == 0x2D || isDigit b ->
          let (number, after) = span isNumberByte bytes in
          if all isDigit number
            then number ++ outside after
            else 0x30 : outside after
      | otherwise -> b : outside rest


inside :: [Word8] -> [Word8]
inside bytes =
  case bytes of
    [] -> []
    0x5C : c : rest -> 0x5C : c : inside rest
    b : rest
      | b == 0x22 -> b : outside rest
      | otherwise -> b : inside rest


byteList :: BS.ByteString -> [Word8]
byteList =
  BS.foldr (:) []


isDigit :: Word8 -> Bool
isDigit b =
  b >= 0x30 && b <= 0x39


isNumberByte :: Word8 -> Bool
isNumberByte b =
  isDigit b || b == 0x2D || b == 0x2B || b == 0x2E || b == 0x65 || b == 0x45



-- REPLIES


data Action
  = Send E.Value
  | Check FilePath FilePath [FilePath]     -- root, the file that was opened or saved, the files to check (it first)
  | Symbols Id [Char] (Maybe [Char])       -- the request, the URI, the open text
  | Stop Bool                              -- True: after `shutdown`


reply :: Id -> E.Value -> E.Value
reply ident result =
  E.object [ "jsonrpc" ==> E.chars "2.0", "id" ==> encodeId ident, "result" ==> result ]


errorReply :: E.Value -> Int -> [Char] -> E.Value
errorReply ident code message =
  E.object
    [ "jsonrpc" ==> E.chars "2.0"
    , "id" ==> ident
    , "error" ==> E.object [ "code" ==> E.int code, "message" ==> E.chars message ]
    ]


-- | the answer to a message that cannot be read
parseErrorReply :: [Char] -> E.Value
parseErrorReply why =
  errorReply E.null (-32700) why


encodeId :: Id -> E.Value
encodeId ident =
  case ident of
    IdInt n -> E.int n
    IdString s -> E.jsonString s


capabilities :: E.Value
capabilities =
  E.object
    [ "capabilities" ==>
        E.object
          [ "textDocumentSync" ==>
              E.object
                [ "openClose" ==> E.bool True
                , "change" ==> E.int 0
                , "save" ==> E.object [ "includeText" ==> E.bool True ]
                ]
          , "documentSymbolProvider" ==> E.bool True
          ]
    , "serverInfo" ==> E.object [ "name" ==> E.chars "ficus" ]
    ]



-- STEP


-- | `place`: where the document of a DidOpen is (Lsp.Server finds it)
step :: State -> Maybe Place -> Message -> (State, [Action])
step state@(State docs published shutdown) place message =
  case message of
    Initialize i ->
      (state, [ Send (reply i capabilities) ])

    Initialized ->
      (state, [])

    Shutdown i ->
      (State docs published True, [ Send (reply i E.null) ])

    Exit ->
      (state, [ Stop shutdown ])

    DidOpen uri source ->
      let newState = State (Map.insert uri (Doc place source) docs) published shutdown in
      (newState, check newState uri)

    DidSave uri saved ->
      case Map.lookup uri docs of
        Nothing ->
          (state, [])

        Just (Doc p old) ->
          let newState = State (Map.insert uri (Doc p (maybe old id saved)) docs) published shutdown in
          (newState, check newState uri)

    DidClose uri ->
      (State (Map.delete uri docs) published shutdown, [])

    DocumentSymbol i uri ->
      (state, [ Symbols i uri (fmap _text (Map.lookup uri docs)) ])

    UnknownRequest i method ->
      (state, [ Send (errorReply (encodeId i) (-32601) ("unknown method " ++ method)) ])

    Ignored ->
      (state, [])


check :: State -> [Char] -> [Action]
check (State docs _ _) uri =
  case Map.lookup uri docs of
    Just (Doc (Just (Place path root)) _) ->
      let others = [ p | Doc (Just (Place p r)) _ <- Map.elems docs, r == root, p /= path ]
      in [ Check root path (path : List.sort others) ]

    _ ->
      []



-- THE REPORT OF THE CHILD


-- | the problems of one file; Nothing: of no file
data FileReport =
  FileReport (Maybe FilePath) [Problem]


data Problem =
  Problem
    { _title :: [Char]
    , _span :: Span
    , _message :: [Char]
    }


-- | lines and columns from 1, as the compiler's reports have them (columns in code points)
data Span =
  Span Int Int Int Int


-- | Nothing: there is no report in the text. Other output (notices) may come before it.
parseReport :: BS.ByteString -> IO (Maybe [FileReport])
parseReport output =
  let (_, found) = BS.breakSubstring "{\"type\":" output in
  if BS.null found
    then return Nothing
    else
      do  result <- D.fromByteString reportDecoder found
          case result of
            Right reports -> return (Just reports)
            Left _ -> return Nothing


reportDecoder :: D.Decoder () [FileReport]
reportDecoder =
  D.oneOf
    [ D.field "errors" (D.list moduleDecoder)
    , do  path <- D.field "path" (D.oneOf [ Just <$> text, return Nothing ])
          title <- D.field "title" text
          message <- D.field "message" messageText
          return [ FileReport path [ Problem title (Span 1 1 1 1) message ] ]
    ]


moduleDecoder :: D.Decoder () FileReport
moduleDecoder =
  FileReport
    <$> D.field "path" (Just <$> text)
    <*> D.field "problems" (D.list problemDecoder)


problemDecoder :: D.Decoder () Problem
problemDecoder =
  Problem
    <$> D.field "title" text
    <*> D.field "region" spanDecoder
    <*> D.field "message" messageText


spanDecoder :: D.Decoder () Span
spanDecoder =
  do  (sr, sc) <- D.field "start" positionDecoder
      (er, ec) <- D.field "end" positionDecoder
      return (Span sr sc er ec)


positionDecoder :: D.Decoder () (Int, Int)
positionDecoder =
  (,) <$> D.field "line" D.int <*> D.field "column" D.int


-- | a message of a report: strings and styled strings, here without the style
messageText :: D.Decoder () [Char]
messageText =
  concat <$> D.list (D.oneOf [ text, D.field "string" text ])


-- | the report of a child that ended without one
crashReport :: [Char] -> [Char] -> [FileReport]
crashReport how output =
  [ FileReport Nothing
      [ Problem "COMPILER CRASH" (Span 1 1 1 1)
          ("The check of this project " ++ how ++ ". The language server is still running; saving again starts a new check."
            ++ (if null output then "" else "\n\n" ++ take 2000 output))
      ]
  ]



-- DIAGNOSTICS


-- | the notifications after a check: `files` are the report's problems with the path of each file (canonical) and its text. Every file
-- that had diagnostics before, and every open file of the project, gets its list again, so that a fixed one is cleared.
publish :: State -> FilePath -> [(FilePath, [Char], [Problem])] -> (State, [E.Value])
publish state@(State docs published shutdown) root files =
  let
    found =
      Map.fromListWith (\new old -> old ++ new)
        [ (uriFor state path, map (diagnostic (List.lines source)) problems) | (path, source, problems) <- files, not (null problems) ]

    open =
      [ uri | (uri, Doc (Just (Place _ r)) _) <- Map.toList docs, r == root ]

    cleared =
      Map.fromList [ (uri, []) | uri <- Map.findWithDefault [] root published ++ open ]

    all_ =
      Map.union found cleared
  in
  ( State docs (Map.insert root (Map.keys found) published) shutdown
  , [ notification uri diagnostics | (uri, diagnostics) <- Map.toList all_ ]
  )


uriFor :: State -> FilePath -> [Char]
uriFor (State docs _ _) path =
  case [ uri | (uri, Doc (Just (Place p _)) _) <- Map.toList docs, p == path ] of
    uri : _ -> uri
    [] -> pathToUri path


notification :: [Char] -> [E.Value] -> E.Value
notification uri diagnostics =
  E.object
    [ "jsonrpc" ==> E.chars "2.0"
    , "method" ==> E.chars "textDocument/publishDiagnostics"
    , "params" ==> E.object [ "uri" ==> E.chars uri, "diagnostics" ==> E.array diagnostics ]
    ]


diagnostic :: [[Char]] -> Problem -> E.Value
diagnostic sourceLines (Problem title region message) =
  E.object
    [ "range" ==> range sourceLines region
    , "severity" ==> E.int 1
    , "code" ==> E.chars title
    , "source" ==> E.chars "ficus"
    , "message" ==> E.chars message
    ]



-- POSITIONS


-- | the compiler counts code points from 1, LSP UTF-16 code units from 0
range :: [[Char]] -> Span -> E.Value
range sourceLines (Span sr sc er ec) =
  E.object [ "start" ==> position sourceLines sr sc, "end" ==> position sourceLines er ec ]


position :: [[Char]] -> Int -> Int -> E.Value
position sourceLines row col =
  let
    line =
      case drop (row - 1) sourceLines of
        l : _ -> filter (/= '\r') l       -- the compiler does not count a carriage return
        [] -> ""

    before = take (col - 1) line
    units = sum (map width before) + max 0 (col - 1 - length before)
  in
  E.object [ "line" ==> E.int (max 0 (row - 1)), "character" ==> E.int (max 0 units) ]


width :: Char -> Int
width c =
  if Char.ord c >= 0x10000 then 2 else 1



-- DOCUMENT SYMBOLS


-- | the declarations of the parsed module; a module that does not parse has none (L4 will do better)
symbolsReply :: Id -> Bool -> [Char] -> IO E.Value
symbolsReply ident fic source =
  do  result <- ElmStrict.parse fic (ElmStrict.isElmModule fic) Parse.Application (BU.fromString source)
      case result of
        Right modul -> return (reply ident (E.array (moduleSymbols (List.lines source) modul)))
        Left _ -> return (reply ident (E.array []))


data Symbol =
  Symbol
    { _symbolName :: [Char]
    , _kind :: Int
    , _whole :: A.Region
    , _selection :: A.Region
    , _children :: [Symbol]
    }


moduleSymbols :: [[Char]] -> Src.Module -> [E.Value]
moduleSymbols sourceLines (Src.Module _ _ _ _ values unions aliases _ effects) =
  let
    named = [ (N.toChars name, value) | value@(A.At _ (Src.Value (A.At _ name) _ _ _)) <- values ]

    -- a member of a `where` block has the name Type$$member (Parse.Members); a `derive` line is no declaration
    members = [ (tipe, valueSymbol 6 member value) | (full, value) <- named, Just (tipe, member) <- [splitMember full] ]

    plain = [ valueSymbol 12 name value | (name, value) <- named, splitMember name == Nothing, take 1 name /= "$" ]

    symbols =
      plain
      ++ map (unionSymbol members) unions
      ++ map aliasSymbol aliases
      ++ portSymbols effects
  in
  map (encodeSymbol sourceLines) (List.sortOn _whole symbols)


splitMember :: [Char] -> Maybe ([Char], [Char])
splitMember name =
  case List.break (== '$') name of
    (tipe@(_ : _), '$' : '$' : member@(_ : _)) -> if take 1 member == "$" then Nothing else Just (tipe, member)
    _ -> Nothing


valueSymbol :: Int -> [Char] -> A.Located Src.Value -> Symbol
valueSymbol functionKind name (A.At region (Src.Value (A.At nameRegion _) args _ _)) =
  -- 6 method, 12 function, 13 variable
  let kind = if null args && functionKind == 12 then 13 else functionKind in
  Symbol name kind (A.mergeRegions (earlier nameRegion region) region) nameRegion []


earlier :: A.Region -> A.Region -> A.Region
earlier a b =
  if a < b then a else b


unionSymbol :: [([Char], Symbol)] -> A.Located Src.Union -> Symbol
unionSymbol members (A.At region (Src.Union (A.At nameRegion name) _ ctors)) =
  let
    tipe = T.nameToChars name
    constructors = [ Symbol (N.toChars ctor) 22 r r [] | (A.At r ctor, _) <- ctors ]
    own = [ symbol | (t, symbol) <- members, t == tipe ]
    whole = List.foldl' A.mergeRegions region (map _whole own)
  in
  Symbol tipe 10 whole nameRegion (constructors ++ own)


aliasSymbol :: A.Located Src.Alias -> Symbol
aliasSymbol (A.At region (Src.Alias (A.At nameRegion name) _ (A.At _ tipe))) =
  let
    -- 23 struct, 5 class
    kind =
      case tipe of
        Src.TRecord _ _ -> 23
        _ -> 5
  in
  Symbol (T.nameToChars name) kind region nameRegion []


portSymbols :: Src.Effects -> [Symbol]
portSymbols effects =
  case effects of
    Src.Ports ports -> [ Symbol (N.toChars name) 12 r r [] | Src.Port (A.At r name) _ <- ports ]
    _ -> []


encodeSymbol :: [[Char]] -> Symbol -> E.Value
encodeSymbol sourceLines (Symbol name kind whole selection children) =
  E.object
    [ "name" ==> E.chars name
    , "kind" ==> E.int kind
    , "range" ==> range sourceLines (spanOf whole)
    , "selectionRange" ==> range sourceLines (spanOf selection)
    , "children" ==> E.array (map (encodeSymbol sourceLines) children)
    ]


spanOf :: A.Region -> Span
spanOf (A.Region start end) =
  let
    (sr, sc) = A.toEditorRowCol start
    (er, ec) = A.toEditorRowCol end
  in
  Span sr sc er ec



-- PATHS AND URIS


isSourcePath :: FilePath -> Bool
isSourcePath path =
  List.isSuffixOf ".elm" path || List.isSuffixOf ".fic" path


-- | the file of a `file:` URI; on Windows `file:///c%3A/a` is `c:/a`
uriToPath :: [Char] -> Maybe FilePath
uriToPath uri =
  case List.stripPrefix "file://" uri of
    Just rest@('/' : _) ->
      let path = BU.toString (BS.pack (percentBytes rest)) in
      case path of
        '/' : drive : ':' : more | Char.isAlpha drive -> Just (drive : ':' : more)
        _ -> Just path

    _ ->
      Nothing


percentBytes :: [Char] -> [Word8]
percentBytes chars =
  case chars of
    [] -> []
    '%' : a : b : rest | isHex a && isHex b ->
      fromIntegral (hexValue [a, b]) : percentBytes rest
    c : rest ->
      byteList (BU.fromString [c]) ++ percentBytes rest


pathToUri :: FilePath -> [Char]
pathToUri path =
  let
    slashed = map (\c -> if c == '\\' then '/' else c) path
    absolute = if take 1 slashed == "/" then slashed else '/' : slashed
  in
  "file://" ++ concatMap percentEncode (byteList (BU.fromString absolute))


percentEncode :: Word8 -> [Char]
percentEncode b =
  let c = Char.chr (fromIntegral b) in
  if b < 0x80 && (Char.isAlphaNum c || elem c ("/-._~" :: [Char]))
    then [c]
    else [ '%', hexDigit (fromIntegral b `div` 16), hexDigit (fromIntegral b `mod` 16) ]


hexDigit :: Int -> Char
hexDigit n =
  Char.toUpper (Char.intToDigit n)
