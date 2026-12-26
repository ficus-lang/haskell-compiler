{-# LANGUAGE QuasiQuotes #-}
module KernelParser where

-- Bytes.Chomp, Bytes.Cursor, Parse.Primitives, Parse.Keyword: places in a buffer.

import Data.Word (Word8, Word32, Word64)
import qualified Data.ByteString as BS
import qualified Data.ByteString.UTF8 as Utf8String
import qualified Data.Char as Char

import qualified Bytes.Chomp as Chomp
import qualified Bytes.Cursor as C
import qualified Data.Utf8 as Utf8
import qualified Elm.String as ES
import qualified Json.String as Json
import qualified KernelShow as Show
import qualified Parse.Keyword as Keyword
import qualified Parse.Primitives as P
import qualified Reporting.Annotation as A
import qualified String as S


-- CHOMP


-- | every character there is, and after that every place of the invalid buffers
chompLines :: IO [String]
chompLines =
  do  upper <- classes Chomp.chompUpper
      lower <- classes Chomp.chompLower
      inner <- classes Chomp.chompInner
      utf8 <- classes P.skipUtf8
      upperRaw <- mapM (walked Chomp.chompUpper) buffers
      lowerRaw <- mapM (walked Chomp.chompLower) buffers
      innerRaw <- mapM (walked Chomp.chompInner) buffers
      utf8Raw <- mapM (walked P.skipUtf8) buffers
      return
        [ "upper " ++ upper, "lower " ++ lower, "inner " ++ inner, "utf8 " ++ utf8
        , "upper " ++ Show.list id upperRaw, "lower " ++ Show.list id lowerRaw, "inner " ++ Show.list id innerRaw, "utf8 " ++ Show.list id utf8Raw
        ]


buffers :: [BS.ByteString]
buffers =
  Show.raws ++ map (\seed -> BS.pack (map byte (Show.randoms 40 seed))) [1 .. 200]
  where
    byte n = if n `mod` 3 == 0 then fromIntegral (n `mod` 256) else if n `mod` 3 == 1 then fromIntegral (128 + n `mod` 64) else fromIntegral (192 + n `mod` 56)


classes :: (P.Pos -> P.Pos -> Word8 -> P.Pos) -> IO String
classes chomp =
  do  sums <- mapM (\block -> walked chomp (Utf8String.fromString (blockOf block))) [0 .. 271]
      return (show (Show.checksum (concatMap (map (fromIntegral . Char.ord)) sums)) ++ " " ++ concat (take 3 sums))


blockOf :: Int -> String
blockOf block =
  map Char.chr (filter (\n -> n < 0xD800 || n > 0xDFFF) [block * 4096 .. block * 4096 + 4095])


-- | how far the function goes from each place, as a checksum if there are many
walked :: (P.Pos -> P.Pos -> Word8 -> P.Pos) -> BS.ByteString -> IO String
walked chomp raw =
  do  result <- P.fromByteString (walker chomp) (\_ -> ()) raw
      case result of
        Left () -> return "-"
        Right steps -> return (Show.bytes (BS.pack steps))


walker :: (P.Pos -> P.Pos -> Word8 -> P.Pos) -> P.Parser () [Word8]
walker chomp =
  P.Parser $ \_ (P.State pos end indent cursor modes) ->
    let size = P.minus end pos
        steps = map stepAt [0 .. size - 1]
        stepAt i = let here = P.plus pos i in fromIntegral (P.minus (chomp here end (P.byteAt here 0)) here)
    in
    -- read while the buffer is there
    sum (map fromIntegral steps :: [Int]) `seq` P.cok steps (P.State end end indent cursor modes)


-- CURSOR


cursorLines :: [String]
cursorLines =
  [ "slide " ++ Show.list (\n -> cursor (C.slide (C.fromWord64 n) 3)) places
  , "newline " ++ Show.list (\n -> cursor (C.newline (C.fromWord64 n))) places
  , "back " ++ Show.list (\n -> cursor (C.back (C.slide (C.fromWord64 n) 9) 4)) places
  , "toWord64 " ++ Show.list (\n -> show (C.toWord64 (C.newline (C.fromWord64 n)))) places
  , "compare " ++ concatMap (\x -> concatMap (\y -> Show.order (C.compareCursor (C.fromWord64 x) (C.fromWord64 y)) ++ Show.bool (C.eqCursor (C.fromWord64 x) (C.fromWord64 y))) places) places
  , "isLineStart " ++ concatMap (\n -> Show.bool (P.isLineStart (C.fromWord64 n))) places
  ]


places :: [Word64]
places =
  [ 0, 1, 70000, 4294967295, 4294967296, 4294967300, 8589934591, 8589934592, 429496729600001, 18446744069414584320 ]


cursor :: C.Cursor -> String
cursor c =
  show (C.toRow c) ++ ":" ++ show (C.toCol c)


region :: A.Region -> String
region (A.Region start end) =
  cursor start ++ "-" ++ cursor end


-- PARSER


data Problem
  = Expect String C.Cursor
  | End C.Cursor
  | In String Problem C.Cursor


problem :: Problem -> String
problem p =
  case p of
    Expect what c -> "!" ++ what ++ cursor c
    End c -> "!end" ++ cursor c
    In what inner c -> what ++ cursor c ++ "(" ++ problem inner ++ ")"


data Exp
  = Var S.String
  | Paren (A.Located Exp)
  | Let [(A.Located S.String, Exp)] Exp
  | List [Exp]
  | Pair Exp Exp
  | Unit A.Region


exp_ :: Exp -> String
exp_ e =
  case e of
    Var name -> Show.string name
    Paren (A.At r x) -> "(" ++ region r ++ exp_ x ++ ")"
    Let defs body -> "let" ++ Show.list (\(A.At r name, x) -> region r ++ Show.string name ++ "=" ++ exp_ x) defs ++ exp_ body
    List xs -> Show.list exp_ xs
    Pair a b -> "<" ++ exp_ a ++ ";" ++ exp_ b ++ ">"
    Unit r -> "()" ++ region r


parserLines :: IO [String]
parserLines =
  do  expressions <- mapM (\source -> P.fromByteString (spaces >> expression) End (Utf8String.fromString source)) sources
      keywords <- mapM (\source -> mapM (\k -> P.fromByteString k End (Utf8String.fromString source)) allKeywords) keywordSources
      garbage <- mapM (\raw -> P.fromByteString (spaces >> expression) End raw) buffers
      nested <- P.fromByteString (spaces >> expression) End (Utf8String.fromString (replicate 2000 '(' ++ "x" ++ replicate 2000 ')'))
      snippets <- mapM snippet sources
      indents <- P.fromByteString indented End (Utf8String.fromString "    x\n  y")
      return
        [ "expression " ++ Show.list (either problem exp_) expressions
        , "keyword " ++ Show.list (concatMap (either (\p -> problem p ++ ",") (\_ -> "ok,"))) keywords
        , "garbage " ++ Show.list (either problem exp_) garbage
        , "nested " ++ show (length (either problem exp_ nested))
        , "snippet " ++ Show.list (either problem id) snippets
        , "indent " ++ either problem (Show.list id) indents
        ]


sources :: [String]
sources =
  [ "", "x", " x ", "(x)", "( x", "()", "[]", "[a,b , c]", "[a,]", "[a b]", "(a,b)", "(a,b", "let x = y in z", "let\n  x = y\n  zz = [x,\n y]\nin\n(x, zz)"
  , "let x = y\n z = w in q", "let in x", "letx", "let_", "let x=y inz", "let x = in z", "\233t\233", "(\233, \1080\1084\1103)", "\8364", "x\8364", "(let a = b in a)", "((((a))))", "let\n    a = b\n   c = d in a", "X", "[let x = a in x, ()]"
  ]


keywordSources :: [String]
keywordSources =
  [ "", "t", "type", "typed", "type_", "type1", "type\233", "type\8364", "type ", "types", "alias", "port", "if", "i", "ifx", "in", "infix", "then", "else", "case", "of", "let", "left", "right", "non", "module", "import", "exposing", "as", "effect", "where", "command", "subscription", "subscription\128512", "subscriptio", "Type", "i\233", "derive" ]


allKeywords :: [P.Parser Problem ()]
allKeywords =
  map (\k -> k (Expect "k"))
    [ Keyword.type_, Keyword.alias_, Keyword.port_, Keyword.if_, Keyword.then_, Keyword.else_, Keyword.case_, Keyword.of_, Keyword.let_, Keyword.in_, Keyword.infix_, Keyword.left_, Keyword.right_
    , Keyword.non_, Keyword.module_, Keyword.import_, Keyword.exposing_, Keyword.as_, Keyword.effect_, Keyword.where_, Keyword.command_, Keyword.subscription_
    ]


expression :: P.Parser Problem Exp
expression =
  P.oneOf (Expect "expression")
    [ letExp
    , fmap Var (token (lower (Expect "name")))
    , P.inContext (In "paren") (P.word1 0x28 {-(-} (Expect "open")) paren
    , P.specialize (In "list") (P.word1 0x5B {-[-} (Expect "open") >> spaces >> listItems)
    ]


paren :: P.Parser Problem Exp
paren =
  do  spaces
      P.oneOf (Expect "in paren")
        [ do  start <- P.getPosition
              unit <- P.getRegion (P.word1 0x29 {-)-} (Expect "close"))
              spaces
              A.At _ () <- P.addEnd start ()
              return (Unit unit)
        , do  first <- P.addLocation expression
              P.oneOf (Expect "comma or close")
                [ do  P.word1 0x2C {-,-} (Expect "comma")
                      spaces
                      second <- expression
                      token (P.word1 0x29 {-)-} (Expect "close"))
                      return (Pair (A.toValue first) second)
                , do  token (P.word1 0x29 {-)-} (Expect "close"))
                      return (Paren first)
                ]
        ]


listItems :: P.Parser Problem Exp
listItems =
  P.oneOfWithFallback [ expression >>= \first -> items [first] ] (List []) >>= \list ->
  token (P.word1 0x5D {-]-} (Expect "end of list")) >> return list


items :: [Exp] -> P.Parser Problem Exp
items done =
  P.oneOfWithFallback
    [ do  P.word1 0x2C {-,-} (Expect "comma")
          spaces
          item <- expression
          items (item : done)
    ]
    (List (reverse done))


letExp :: P.Parser Problem Exp
letExp =
  do  P.inContext (In "let") (Keyword.let_ (Expect "let")) spaces
      defs <- P.withIndent (definitions [])
      token (Keyword.in_ (Expect "in"))
      body <- P.specialize (In "body") expression
      return (Let defs body)


definitions :: [(A.Located S.String, Exp)] -> P.Parser Problem [(A.Located S.String, Exp)]
definitions done =
  P.oneOfWithFallback
    [ do  name <- P.addLocation (lower (Expect "definition"))
          spaces
          P.word2 0x3D 0x20 {-= -} (Expect "equals")
          spaces
          body <- expression
          P.oneOfWithFallback
            [ aligned (Expect "aligned") >> definitions ((name, body) : done) ]
            (reverse ((name, body) : done))
    ]
    (reverse done)


aligned :: (C.Cursor -> x) -> P.Parser x ()
aligned toError =
  P.Parser $ \_ state@(P.State pos end indent cur _) ->
    if P.isAligned indent cur && P.ltAddr pos end then P.eok () state else P.eerr cur toError


token :: P.Parser x a -> P.Parser x a
token parser =
  do  value <- parser
      spaces
      return value


spaces :: P.Parser x ()
spaces =
  P.Parser $ \_ (P.State pos end indent cur modes) ->
    let newPos = eatPos pos end in
    if P.eqAddr pos newPos then P.eok () (P.State newPos end indent cur modes) else P.cok () (P.State newPos end indent (eatCur pos end cur) modes)


eatPos :: P.Pos -> P.Pos -> P.Pos
eatPos pos end
  | P.notLtAddr pos end = pos
  | P.eqIndex pos 0 0x20 || P.eqIndex pos 0 0x0A = eatPos (P.plus pos 1) end
  | otherwise = pos


eatCur :: P.Pos -> P.Pos -> C.Cursor -> C.Cursor
eatCur pos end cur
  | P.notLtAddr pos end = cur
  | P.eqIndex pos 0 0x20 = eatCur (P.plus pos 1) end (P.slide cur 1)
  | P.eqIndex pos 0 0x0A = eatCur (P.plus pos 1) end (P.newline cur)
  | otherwise = cur


lower :: (C.Cursor -> x) -> P.Parser x S.String
lower toError =
  P.Parser $ \_ (P.State pos end indent cur modes) ->
    let first = if P.ltAddr pos end then Chomp.chompLower pos end (P.byteAt pos 0) else pos in
    if P.eqAddr first pos then P.eerr cur toError
    else
      let stop = inner first end
          size = P.minus stop pos
      in
      do  name <- S.fromAddr pos stop
          if name == [S.ascii|in|] then P.eerr cur toError
            else P.cok name (P.State stop end indent (P.slide cur (fromIntegral size)) modes)


inner :: P.Pos -> P.Pos -> P.Pos
inner pos end =
  if P.ltAddr pos end
  then let next = Chomp.chompInner pos end (P.byteAt pos 0) in if P.eqAddr next pos then pos else inner next end
  else pos


snippet :: String -> IO (Either Problem String)
snippet source =
  P.fromByteString whole End (Utf8String.fromString source) >>= \result ->
  case result of
    Left p -> return (Left p)
    Right snip@(P.Snippet anchor pos end _) ->
      do  inside <- P.fromSnippet (spaces >> expression) End snip
          let copy = P.sliceBytes anchor pos end
          return (Right (Show.bytes copy ++ either problem exp_ inside))


whole :: P.Parser Problem P.Snippet
whole =
  P.Parser $ \anchor (P.State pos end indent cur modes) ->
    let start = if P.ltAddr pos end then P.plus pos 1 else pos in
    P.cok (P.Snippet anchor start end (P.slide cur 1)) (P.State end end indent cur modes)


indented :: P.Parser Problem [String]
indented =
  do  spaces
      one <- P.withIndent look
      two <- P.withBacksetIndent 3 look
      three <- look
      four <- P.withIndent (lower (Expect "x") >> spaces >> look)
      _ <- lower (Expect "y")
      return [one, two, three, four]


look :: P.Parser x String
look =
  P.Parser $ \_ state@(P.State _ _ indent cur _) ->
    P.eok (show (P.indentWord indent) ++ Show.bool (P.isAligned indent cur) ++ Show.bool (P.isIndented indent cur) ++ show (P.distanceToIndent indent cur :: Word32)) state


-- ELM AND JSON STRINGS


stringLines :: IO [String]
stringLines =
  do  comments <- mapM (\source -> P.fromByteString whole End (Utf8String.fromString ('-' : source)) >>= \r -> return (either problem (Show.builder . Json.toBuilder . Json.fromComment) r)) (Show.texts ++ ["a\r\nb\\\"\r", "\n", "\r\r", "\233\n\8364\\\128512\"", concat (replicate 5000 "x\ny")])
      snippets <- mapM (\source -> P.fromByteString whole End (Utf8String.fromString ('-' : source)) >>= \r -> either (\p -> return (problem p)) (\snip -> fmap (Show.builder . Json.toBuilder) (Json.fromSnippet snip)) r) sources
      chunked <- P.fromByteString chunks End (Utf8String.fromString "abc\233\8364def")
      return
        [ "comment " ++ Show.list id comments
        , "snippet " ++ Show.list id snippets
        , "chunks " ++ either problem (Show.builder . ES.toBuilder) chunked
        , "chunks " ++ Show.list (\n -> Show.builder (Utf8.toBuilder (ES.fromChunks [ES.CodePoint n]))) [0, 9, 10, 127, 128, 4095, 4096, 43981, 55295, 65534, 65535, 65536, 65537, 128512, 1114111]
        , "chunks " ++ Show.builder (ES.toBuilder (ES.fromChunks []))
        ]


chunks :: P.Parser Problem ES.String
chunks =
  P.Parser $ \_ (P.State pos end indent cur modes) ->
    P.cok (ES.fromChunks [ES.Slice pos 3, ES.Escape 0x6E, ES.Slice (P.plus pos 3) 5, ES.CodePoint 233, ES.Slice (P.plus pos 8) 3, ES.Escape 0x22]) (P.State end end indent cur modes)
