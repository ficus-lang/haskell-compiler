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
  , Ask(..)
  , hoverReply
  , definitionReply
  , nullReply
  , indexOf
  , openText
  , Options(..)
  , checkSeconds
  , addResults
  , forget
  , isStale
  , symbolsOf
  , parseSymbols
  , codeActionReply
  , rehinted
  , logMessage
  , timeoutReport
  , step
  , FileReport(..)
  , Problem(..)
  , Span(..)
  , parseReport
  , crashReport
  , publish
  , uriToPath
  , isSourcePath
  )
  where

-- L1 (docs/notes/LSP-D.md): what `fmn lsp` answers, without any input or output: the messages, the state, the diagnostics made
-- from the child's `--report=json` text, the document symbols. Lsp.Transport frames the messages, Lsp.Server does the rest.
-- Translated by t5 later (the self-hosted twin, L5): plain Haskell.

import qualified Data.ByteString as BS
import qualified Data.ByteString.Builder as B
import qualified Data.ByteString.Lazy as LBS
import qualified Data.ByteString.UTF8 as BU
import qualified Data.Char as Char
import qualified Data.List as List
import qualified Data.Map.Strict as Map
import qualified Data.Set as Set
import Data.Word (Word8)

import qualified AST.Prim.Name as N
import qualified AST.Prim.TypeName as T
import qualified Lsp.Hints as Hints
import qualified Lsp.Index as Index
import qualified Lsp.Query as Query
import qualified Parse.Recover as Recover
import qualified AST.Source as Src
import qualified Firmiana.ElmStrict as ElmStrict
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
    , _indexes :: Map.Map FilePath Index.Index  -- L2: the last good index of each file, by canonical path
    , _extra :: Extra
    }


-- | L2b
data Extra =
  Extra
    { _options :: Options
    , _broken :: Set.Set FilePath                -- files whose last check gave no index
    , _errors :: Map.Map [Char] [([Char], Problem)]   -- by URI: the errors last published, each with the text it is of (L5)
    , _symbols :: Map.Map [Char] E.Value         -- by URI: the symbols of the last text that parsed
    , _typed :: Map.Map [Char] [([Char], Int)]   -- L5, by URI: the values with an annotation in the buffer's last parse (Lsp.Buffer)
    }


-- | from `initializationOptions`
data Options =
  Options
    { _missingAnnotation :: Bool
    , _checkTimeout :: Int                       -- seconds
    }


defaultOptions :: Options
defaultOptions =
  Options True 30


checkSeconds :: State -> Int
checkSeconds (State _ _ _ _ (Extra (Options _ seconds) _ _ _ _)) =
  seconds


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
  State Map.empty Map.empty False Map.empty (Extra defaultOptions Set.empty Map.empty Map.empty Map.empty)



-- MESSAGES


-- | a request's id as it was written (L2: echoed byte for byte)
newtype Id =
  Id BS.ByteString


data Ask
  = Hover
  | Definition


data Message
  = Initialize Id Options
  | Initialized
  | Shutdown Id
  | Exit
  | DidOpen [Char] [Char]              -- URI, text
  | DidSave [Char] (Maybe [Char])      -- URI, text
  | DidClose [Char]
  | DidChange [Char] [Char]            -- URI, the whole text
  | Deleted [[Char]]                   -- URIs of watched files that are gone
  | CodeAction Id [Char] Int Int       -- URI, first and last line from 0
  | Sync Id                            -- `firmiana/sync`, for tests: answered when no check runs
  | DocumentSymbol Id [Char]
  | Query Id Ask [Char] Int Int        -- URI, line and UTF-16 character from 0
  | UnknownRequest Id [Char]
  | Ignored


-- | Nothing: not JSON, or not a message
parseMessage :: BS.ByteString -> IO (Maybe Message)
parseMessage body =
  do  result <- D.fromByteString messageDecoder (plainNumbers body)
      case result of
        Right message -> return (Just (withId (rawId body) message))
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
            ("initialize", Just i) -> fmap (Initialize i) optionsDecoder
            ("textDocument/didChange", _) ->
              D.field "params" $
                do  uri <- D.field "textDocument" (D.field "uri" text)
                    changes <- D.field "contentChanges" (D.list (D.field "text" text))
                    return (if null changes then Ignored else DidChange uri (last changes))

            ("workspace/didChangeWatchedFiles", _) ->
              D.field "params" (D.field "changes" (fmap gone (D.list ((,) <$> D.field "uri" text <*> D.field "type" D.int))))

            ("textDocument/codeAction", Just i) ->
              D.field "params" $
                do  uri <- D.field "textDocument" (D.field "uri" text)
                    (first, final) <- D.field "range" ((,) <$> D.field "start" (D.field "line" D.int) <*> D.field "end" (D.field "line" D.int))
                    return (CodeAction i uri first final)

            ("firmiana/sync", Just i) -> return (Sync i)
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

            ("textDocument/hover", Just i) -> query i Hover
            ("textDocument/definition", Just i) -> query i Definition

            (unknown, Just i) ->
              return (UnknownRequest i unknown)

            (_, Nothing) ->
              return Ignored


-- | a deletion is type 3
gone :: [([Char], Int)] -> Message
gone changes =
  Deleted [ uri | (uri, kind) <- changes, kind == 3 ]


optionsDecoder :: D.Decoder () Options
optionsDecoder =
  D.oneOf
    [ D.field "params" (D.field "initializationOptions" (makeOptions
        <$> D.oneOf [ D.field "missingAnnotation" D.bool, return True ]
        <*> D.oneOf [ D.field "checkTimeout" D.int, return 0 ]))
    , return defaultOptions
    ]


makeOptions :: Bool -> Int -> Options
makeOptions missing seconds =
  Options missing (if seconds > 0 then seconds else _checkTimeout defaultOptions)


query :: Id -> Ask -> D.Decoder () Message
query i ask =
  D.field "params" $
    do  uri <- D.field "textDocument" (D.field "uri" text)
        (line, character) <- D.field "position" ((,) <$> D.field "line" D.int <*> D.field "character" D.int)
        return (Query i ask uri line character)


-- | the value of any id: the bytes are read by `rawId`
idDecoder :: D.Decoder () Id
idDecoder =
  D.oneOf [ fmap (const noId) D.int, fmap (const noId) D.jsonString ]


noId :: Id
noId =
  Id "null"


withId :: Maybe BS.ByteString -> Message -> Message
withId raw message =
  let
    put (Id old) = Id (maybe old id raw)
  in
  case message of
    Initialize i options -> Initialize (put i) options
    CodeAction i uri first final -> CodeAction (put i) uri first final
    Sync i -> Sync (put i)
    Shutdown i -> Shutdown (put i)
    DocumentSymbol i uri -> DocumentSymbol (put i) uri
    Query i ask uri line character -> Query (put i) ask uri line character
    UnknownRequest i method -> UnknownRequest (put i) method
    _ -> message


-- | the value of the member "id" of the message's object, as written: a number or a string
rawId :: BS.ByteString -> Maybe BS.ByteString
rawId body =
  fmap BS.pack (memberId 0 (byteList body))


memberId :: Int -> [Word8] -> Maybe [Word8]
memberId depth bytes =
  case bytes of
    [] -> Nothing
    b : rest
      | b == 0x22 ->
          let
            (string, after) = stringToken rest
          in
          case dropWhile isBlank after of
            0x3A : value | depth == 1 && string == [ 0x69, 0x64, 0x22 ] -> Just (valueToken (dropWhile isBlank value))
            _ -> memberId depth after
      | b == 0x7B || b == 0x5B -> memberId (depth + 1) rest
      | b == 0x7D || b == 0x5D -> memberId (depth - 1) rest
      | otherwise -> memberId depth rest


-- | after an opening quote: the string with its closing quote, and the rest
stringToken :: [Word8] -> ([Word8], [Word8])
stringToken bytes =
  case bytes of
    [] -> ([], [])
    0x5C : c : rest -> let (more, after) = stringToken rest in (0x5C : c : more, after)
    b : rest
      | b == 0x22 -> ([ b ], rest)
      | otherwise -> let (more, after) = stringToken rest in (b : more, after)


valueToken :: [Word8] -> [Word8]
valueToken bytes =
  case bytes of
    0x22 : rest -> 0x22 : fst (stringToken rest)
    _ -> takeWhile isNumberByte bytes


isBlank :: Word8 -> Bool
isBlank b =
  b == 0x20 || b == 0x09 || b == 0x0A || b == 0x0D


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
          if all isDigit number && length number <= 9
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
  | Answer Id Ask [Char] Int Int           -- hover or definition (L2)
  | Stop Bool                              -- True: after `shutdown`
  | IfGone [Char]                          -- a closed document: forget it when its file is gone
  | Forget [Char]                          -- a deleted file
  | CodeActions Id [Char] Int Int
  | WhenIdle Id
  | Rehint [Char] [Char] [Char]            -- L5: the URI, the text before and the text of a changed buffer: parse it (Lsp.Buffer), then `rehinted`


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
    Id raw -> E.String (B.byteString raw)


capabilities :: E.Value
capabilities =
  E.object
    [ "capabilities" ==>
        E.object
          [ "textDocumentSync" ==>
              E.object
                [ "openClose" ==> E.bool True
                , "change" ==> E.int 1
                , "save" ==> E.object [ "includeText" ==> E.bool True ]
                ]
          , "documentSymbolProvider" ==> E.bool True
          , "hoverProvider" ==> E.bool True
          , "definitionProvider" ==> E.bool True
          , "codeActionProvider" ==> E.bool True
          ]
    , "serverInfo" ==> E.object [ "name" ==> E.chars "firmiana" ]
    ]



-- STEP


-- | `place`: where the document of a DidOpen is (Lsp.Server finds it)
step :: State -> Maybe Place -> Message -> (State, [Action])
step state@(State docs published shutdown indexes extra@(Extra options broken errors symbols typed)) place message =
  let
    withDocs found = State found published shutdown indexes extra
  in
  case message of
    Initialize i given ->
      (State docs published shutdown indexes (Extra given broken errors symbols typed), [ Send (reply i capabilities) ])

    Initialized ->
      (state, [ Send (logMessage 3 "fmn lsp: started") ])

    Shutdown i ->
      (State docs published True indexes extra, [ Send (reply i E.null) ])

    Exit ->
      (state, [ Stop shutdown ])

    DidOpen uri source ->
      let
        newState =
          State (Map.insert uri (Doc place source) docs) published shutdown indexes (Extra options broken errors symbols (Map.delete uri typed))
      in
      (newState, check newState uri)

    DidSave uri saved ->
      case Map.lookup uri docs of
        Nothing ->
          (state, [])

        Just (Doc p old) ->
          let newState = withDocs (Map.insert uri (Doc p (maybe old id saved)) docs) in
          (newState, check newState uri)

    DidChange uri source ->
      case Map.lookup uri docs of
        Nothing -> (state, [])
        Just (Doc p old) ->
          -- L5: the buffer's annotations take hints away before a save
          (withDocs (Map.insert uri (Doc p source) docs), if _missingAnnotation options && placed p then [ Rehint uri old source ] else [])

    DidClose uri ->
      -- the errors of a closed file stay; its hints go
      let
        hinted = not (null (hintsFor state uri))
        closed = State (Map.delete uri docs) published shutdown indexes (Extra options broken errors symbols (Map.delete uri typed))
        clear = if hinted then [ Send (notification uri (shown closed uri)) ] else []
      in
      (closed, clear ++ [ IfGone uri ])

    Deleted uris ->
      (state, map Forget uris)

    CodeAction i uri first final ->
      (state, [ CodeActions i uri first final ])

    Sync i ->
      (state, [ WhenIdle i ])

    DocumentSymbol i uri ->
      (state, [ Symbols i uri (fmap _text (Map.lookup uri docs)) ])

    Query i ask uri line character ->
      (state, [ Answer i ask uri line character ])

    UnknownRequest i method ->
      (state, [ Send (errorReply (encodeId i) (-32601) ("unknown method " ++ method)) ])

    Ignored ->
      (state, [])


placed :: Maybe Place -> Bool
placed place =
  case place of
    Just _ -> True
    Nothing -> False


-- | the files of a check: the saved or opened one, the other open ones of its project and the closed ones that have errors
check :: State -> [Char] -> [Action]
check (State docs published _ _ _) uri =
  case Map.lookup uri docs of
    Just (Doc (Just (Place path root)) _) ->
      let
        open = [ p | Doc (Just (Place p r)) _ <- Map.elems docs, r == root ]
        failing = [ p | other <- Map.findWithDefault [] root published, Just p <- [ uriToPath other ], isSourcePath p ]
        others = Set.toList (Set.delete path (Set.fromList (open ++ failing)))
      in
      [ Check root path (path : others) ]

    _ ->
      []


-- | the file is gone: its diagnostics are cleared, its index dropped
forget :: State -> [Char] -> (State, [E.Value])
forget (State docs published shutdown indexes (Extra options broken errors symbols typed)) uri =
  let
    path = uriToPath uri
    same other = other == uri || (path /= Nothing && uriToPath other == path)
    reported = Set.toList (Set.fromList [ other | list <- Map.elems published, other <- list, same other ])
    drop_ m = maybe m (`Map.delete` m) path
  in
  ( State docs (Map.map (filter (not . same)) published) shutdown (drop_ indexes)
      (Extra options (maybe broken (`Set.delete` broken) path) (Map.filterWithKey (\other _ -> not (same other)) errors) (Map.delete uri symbols) typed)
  , [ notification other [] | other <- reported ]
  )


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



timeoutReport :: [Char] -> [FileReport]
timeoutReport how =
  [ FileReport Nothing
      [ Problem "CHECK TIMED OUT" (Span 1 1 1 1)
          ("The check of this project " ++ how ++ ". Saving again starts a new check; the setting firmiana.checkTimeout gives it longer.")
      ]
  ]


-- | `kind`: 1 error, 2 warning, 3 information
logMessage :: Int -> [Char] -> E.Value
logMessage kind message =
  E.object
    [ "jsonrpc" ==> E.chars "2.0"
    , "method" ==> E.chars "window/logMessage"
    , "params" ==> E.object [ "type" ==> E.int kind, "message" ==> E.chars message ]
    ]



-- DIAGNOSTICS


-- | the notifications after a check: `files` are the report's problems with the path of each file (canonical) and its text. Every file
-- that had diagnostics before, and every open file of the project, gets its list again, so that a fixed one is cleared.
publish :: State -> FilePath -> [(FilePath, [Char], [Problem])] -> (State, [E.Value])
publish state@(State docs published shutdown indexes (Extra options broken errors symbols typed)) root files =
  let
    found =
      Map.fromListWith (\new old -> old ++ new)
        [ (uriFor state path, map ((,) source) problems) | (path, source, problems) <- files, not (null problems) ]

    open =
      [ uri | (uri, Doc (Just (Place _ r)) _) <- Map.toList docs, r == root ]

    before =
      Map.findWithDefault [] root published

    cleared =
      Map.fromList [ (uri, []) | uri <- before ++ open ]

    all_ =
      Map.union found cleared

    remaining =
      Map.union found (foldr Map.delete errors before)

    newState =
      State docs (Map.insert root (Map.keys found) published) shutdown indexes (Extra options broken remaining symbols typed)
  in
  ( newState
  , [ notification uri (shown newState uri) | uri <- Map.keys all_ ]
  )


-- | L5: what a file shows: its errors and hints, on the lines of its open buffer where those lines are the checked ones
shown :: State -> [Char] -> [E.Value]
shown state@(State docs _ _ _ (Extra _ _ errors _ _)) uri =
  let
    buffer = fmap _text (Map.lookup uri docs)
    error_ (source, problem) = maybe (diagnostic (List.lines source) problem) id (onBuffer source buffer problem)
  in
  map error_ (Map.findWithDefault [] uri errors) ++ hintsFor state uri


-- | the diagnostic of a problem on the buffer's lines, when its lines are unchanged there
onBuffer :: [Char] -> Maybe [Char] -> Problem -> Maybe E.Value
onBuffer source buffer (Problem title (Span sr sc er ec) message) =
  case buffer of
    Just current ->
      do  first <- Query.mapLine source current (sr - 1)
          final <- Query.mapLine source current (er - 1)
          return (diagnostic (List.lines current) (Problem title (Span (first + 1) sc (final + 1) ec) message))

    Nothing ->
      Nothing


-- | the hints of an open file whose last check gave an index
hintsFor :: State -> [Char] -> [E.Value]
hintsFor state uri =
  [ hint (List.lines buffer) found message | (buffer, found, message) <- hintList state uri ]


-- | the buffer, and the range and message of each hint
hintList :: State -> [Char] -> [([Char], Index.Range, [Char])]
hintList (State docs _ _ indexes (Extra (Options wanted _) broken _ _ typed)) uri =
  case Map.lookup uri docs of
    Just (Doc (Just (Place path _)) buffer) | wanted && not (Set.member path broken) ->
      case Map.lookup path indexes of
        Just index ->
          [ (buffer, found, message) | (_, found, message) <- Hints.hints index buffer (Map.findWithDefault [] uri typed) ]

        Nothing ->
          []

    _ ->
      []


-- | L5: after the parse of a changed buffer (Nothing: it did not parse, the last answer stays); `old` is the text before the change.
-- The file's diagnostics are sent again when the names of its hints changed: an annotation was typed or taken away, or a definition
-- was edited (its hint comes back with the next check).
rehinted :: State -> [Char] -> [Char] -> Maybe [([Char], Int)] -> (State, [E.Value])
rehinted state@(State docs published shutdown indexes (Extra options broken errors symbols typed)) uri old parsed =
  case (parsed, Map.lookup uri docs) of
    (Just names, Just (Doc place _)) ->
      let
        before = State (Map.insert uri (Doc place old) docs) published shutdown indexes (Extra options broken errors symbols typed)
        newState = State docs published shutdown indexes (Extra options broken errors symbols (Map.insert uri names typed))
        name (_, _, message) = message
      in
      if map name (hintList before uri) == map name (hintList newState uri)
        then (newState, [])
        else (newState, [ notification uri (shown newState uri) ])

    _ ->
      (state, [])


hint :: [[Char]] -> Index.Range -> [Char] -> E.Value
hint sourceLines found message =
  E.object
    [ "range" ==> range sourceLines (spanOfIndex found)
    , "severity" ==> E.int 3
    , "code" ==> E.chars "MISSING ANNOTATION"
    , "source" ==> E.chars "firmiana"
    , "message" ==> E.chars message
    ]


uriFor :: State -> FilePath -> [Char]
uriFor (State docs _ _ _ _) path =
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
    , "source" ==> E.chars "firmiana"
    , "message" ==> E.chars message
    ]



-- INDEXES AND THEIR ANSWERS (L2)


-- | after a check of `files`: the indexes it gave; a file without one keeps its old index, which is now stale
addResults :: State -> [FilePath] -> [Index.Index] -> State
addResults (State docs published shutdown indexes (Extra options broken errors symbols typed)) files found =
  let
    indexed = Set.fromList (map Index._path found)
    failed = Set.fromList [ p | p <- files, not (Set.member p indexed) ]
  in
  State docs published shutdown (List.foldl' (\m i -> Map.insert (Index._path i) i m) indexes found)
    (Extra options (Set.union failed (Set.difference broken indexed)) errors symbols typed)


indexOf :: State -> FilePath -> Maybe Index.Index
indexOf (State _ _ _ indexes _) path =
  Map.lookup path indexes


openText :: State -> [Char] -> Maybe [Char]
openText (State docs _ _ _ _) uri =
  fmap _text (Map.lookup uri docs)


-- | why the index of a file is older than what the user has: `disk` is the file's text now. Nothing: it is not.
isStale :: State -> FilePath -> [Char] -> [Char] -> Maybe [Char]
isStale (State docs _ _ _ (Extra _ broken _ _ _)) path source disk =
  let buffers = [ buffer | Doc (Just (Place p _)) buffer <- Map.elems docs, p == path ] in
  if disk /= source || any (/= source) buffers
    then Just "the file changed since the last successful check"
    else if Set.member path broken then Just "this file did not pass the last check" else Nothing


-- | the symbols of a text that parsed are kept; for one that does not, the kept ones answer
symbolsOf :: State -> Id -> [Char] -> Maybe E.Value -> (State, E.Value)
symbolsOf state@(State docs published shutdown indexes (Extra options broken errors symbols typed)) ident uri parsed =
  case parsed of
    Just found ->
      let
        kept = if Map.member uri docs then Map.insert uri found symbols else symbols
      in
      (State docs published shutdown indexes (Extra options broken errors kept typed), reply ident found)

    Nothing ->
      (state, reply ident (Map.findWithDefault (E.array []) uri symbols))


-- | "Add type annotation" for the definitions on the lines (from 0) of the text the user has (the buffer, else the file): L5, for
-- those that are as the last check saw them, in a file that passed it
codeActionReply :: State -> Id -> [Char] -> FilePath -> [Char] -> Int -> Int -> E.Value
codeActionReply state@(State _ _ _ _ (Extra _ broken _ _ typed)) ident uri path disk first final =
  case indexOf state path of
    Just index | not (Set.member path broken) ->
      let buffer = maybe disk id (openText state uri) in
      reply ident (E.array (map (action uri) (Hints.insertions index buffer (Map.findWithDefault [] uri typed) first final)))

    _ ->
      reply ident (E.array [])


action :: [Char] -> Hints.Insertion -> E.Value
action uri (Hints.Insertion line newText) =
  let
    at = E.object [ "line" ==> E.int line, "character" ==> E.int 0 ]
    edit = E.object [ "range" ==> E.object [ "start" ==> at, "end" ==> at ], "newText" ==> E.chars newText ]
  in
  E.object
    [ "title" ==> E.chars "Add type annotation"
    , "kind" ==> E.chars "quickfix"
    , "edit" ==> E.object [ "changes" ==> E.object [ uri ==> E.array [ edit ] ] ]
    ]


nullReply :: Id -> E.Value
nullReply ident =
  reply ident E.null


-- | the Markdown, the spot's range in the indexed source, and whether the index is older than the file
hoverReply :: Id -> [Char] -> [Char] -> Index.Range -> Bool -> E.Value
hoverReply ident markdown source found stale =
  reply ident $
    E.object
      [ "contents" ==> E.object [ "kind" ==> E.chars "markdown", "value" ==> E.chars markdown ]
      , "range" ==> range (List.lines source) (spanOfIndex found)
      , "stale" ==> E.bool stale
      ]


definitionReply :: Id -> FilePath -> [Char] -> Index.Range -> Bool -> State -> E.Value
definitionReply ident path source found stale state =
  reply ident $
    E.object
      [ "uri" ==> E.chars (uriFor state path)
      , "range" ==> range (List.lines source) (spanOfIndex found)
      , "stale" ==> E.bool stale
      ]


spanOfIndex :: Index.Range -> Span
spanOfIndex (Index.Range sr sc er ec) =
  Span sr sc er ec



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


-- | the declarations of the parsed module; of one that does not parse, those that L4's recovery keeps (a broken one is listed
-- when it has a stub)
parseSymbols :: Bool -> [Char] -> IO (Maybe E.Value)
parseSymbols fmn source =
  do  let parse = ElmStrict.parse fmn (ElmStrict.isElmModule fmn) Parse.Application
      let found modul = Just (E.array (moduleSymbols (List.lines source) modul))
      result <- parse (BU.fromString source)
      case result of
        Right modul ->
          return (found modul)

        Left _ ->
          do  salvaged <- Recover.salvage parse source
              case salvaged of
                Just (_, Just (_, modul)) -> return (found modul)
                _ -> return Nothing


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
  -- L4: a stubbed type has a constructor that the source does not have
  map (encodeSymbol sourceLines) (map withoutStubs (List.sortOn _whole symbols))


withoutStubs :: Symbol -> Symbol
withoutStubs (Symbol name kind whole selection children) =
  Symbol name kind whole selection [ child | child <- children, not (List.isPrefixOf "ZzStub" (_symbolName child)) ]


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
  List.isSuffixOf ".elm" path || List.isSuffixOf ".fmn" path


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
