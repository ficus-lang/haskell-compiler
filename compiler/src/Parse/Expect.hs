{-# OPTIONS_GHC -Wall #-}
-- EXPECT-1 (docs/notes/EXPECT-1.md): the pragmas `{-# EXPECT expression #-}`, also in the spelling `{- # EXPECT expression # -}`
-- that elm-format writes.
--
-- A pragma is a block comment that is not inside another comment or a literal. A comment on the left margin that begins like one
-- (`{-#` or `{- #`, a word starting with EXPECT in any case) and is not well formed is an error of `fmn test` (`issues`); the
-- builds of `fmn test` read it as white space where its end can be told (`repair`). `fmn make` does not read them: only the builds of
-- `fmn test` (Build.parseFor, told by the environment variable `variable`) add to each module, after parsing, one function per
-- EXPECT pragma. It returns [] when the expression holds, else the values to print:
--
--     fmnExpect1 () = (\a b -> if a == b then [] else [ Debug.toString a, Debug.toString b ]) <left> <right>    -- a comparison
--     fmnExpect1 () = (\a -> if a then [] else [ Debug.toString () ]) <expression>                             -- anything else
--
-- When that does not compile, the errors shown are those of the form `checkOnly`, which is what the user wrote:
--
--     fmnExpect1 () = if <expression> then [] else []
--
-- The C back end tells the nodes of a module apart by their regions, so no expression is used twice and no added node has the
-- region of another. The expression is parsed from a copy of its text put at its own line and column, so every report of the
-- compiler points at the pragma; the added code is parsed from text put after the last line of the file.
module Parse.Expect
  ( Kind(..)
  , Pragma(..)
  , find
  , issues
  , mentions
  , repair
  , variable
  , valueName
  , hasExpectations
  , inject
  , checkOnly
  )
  where


import qualified Data.ByteString as BS
import qualified Data.ByteString.Char8 as BS8
import qualified Data.ByteString.UTF8 as BU
import qualified Data.Char as Char
import qualified Data.List as List
import Data.Word (Word8)

import qualified AST.Prim.Module as Module
import qualified AST.Prim.Name as N
import qualified AST.Prim.Operator as Op
import qualified AST.Source as Src
import qualified Parse.ElmStrict as ElmStrict
import qualified Parse.Expression as Expression
import qualified Parse.Primitives as P
import qualified Parse.RangeImport as RangeImport
import qualified Parse.RangeSugar as RangeSugar
import qualified Parse.Space as Space
import qualified Reporting.Annotation as A
import qualified Reporting.Error.Syntax as E
import qualified String as S


-- | set (not empty) in the builds of `fmn test`
variable :: String
variable =
  "FIRMIANA_EXPECT_BUILD"



-- PRAGMAS


data Kind = Expect | ExpectCrash | ExpectOutput


data Pragma =
  Pragma
    { _kind :: Kind
    , _line :: Int                  -- of the `{-`
    , _open :: Int                  -- its column
    , _row :: Int                   -- of the first character of the expression
    , _col :: Int
    , _text :: BS.ByteString        -- the expression, as written
    }


-- | the pragmas of a source file, in their order
find :: BS.ByteString -> [Pragma]
find source =
  [ p | Good p <- scan source ]


-- | the comments that begin like a pragma on the left margin and are none: line, what is wrong
issues :: BS.ByteString -> [(Int, String)]
issues source =
  [ (line, why) | Bad line why _ <- scan source ]


-- | the source with white space for each comment of `issues` that does not end where its writer ends it (it ends early, or
-- runs on) and would take the module with it. Lines stay where they are
repair :: BS.ByteString -> BS.ByteString
repair source =
  List.foldl' blank source [ range | Bad _ _ (Just range) <- scan source ]
  where
    blank text (from, to) =
      let
        (before, rest) = BS.splitAt from text
        (inside, after) = BS.splitAt (to - from) rest
      in
      BS.concat [ before, spaces inside, after ]

    spaces text =
      let n = lineEnd text 0
      in
      if n >= BS.length text then BS.replicate n 0x20
      else BS.concat [ BS.replicate n 0x20, BS.take 1 (BS.drop n text), spaces (BS.drop (n + 1) text) ]


-- | the line of the first text that begins like a pragma, wherever it is: also in a comment or a string
mentions :: BS.ByteString -> Maybe Int
mentions source =
  go 0 1
  where
    go i line
      | i >= BS.length source = Nothing
      | BS.index source i == 0x0A = go (i + 1) (line + 1)
      | beginsPragma i = Just line
      | otherwise = go (i + 1) line

    beginsPragma i =
      let
        hash = skipWhile source (== 0x20) (i + 2)
        wordStart = skipWhile source isSpaceByte (hash + 1)
      in
      byte source i == 0x7B && byte source (i + 1) == 0x2D && byte source hash == 0x23
      && map Char.toUpper (BS8.unpack (BS.take 6 (BS.drop wordStart source))) == "EXPECT"


data Found
  = Good Pragma
  | Bad Int String (Maybe (Int, Int))     -- line, what is wrong, what `repair` blanks


scan :: BS.ByteString -> [Found]
scan source =
  walk source 0 1 1 []


walk :: BS.ByteString -> Int -> Int -> Int -> [Found] -> [Found]
walk source i row col found
  | i >= BS.length source = reverse found
  | otherwise =
      let
        next j = let (row', col') = advance source i j row col in walk source j row' col' found
        c = byte source i
      in
      if c == 0x2D && byte source (i + 1) == 0x2D then             -- --
        next (lineEnd source i)
      else if c == 0x7B && byte source (i + 1) == 0x2D then        -- {-
        let
          (j, this) = comment source i row col
          (row', col') = advance source i j row col
        in
        walk source j row' col' (maybe found (: found) this)
      else if c == 0x22 || c == 0x27 then                          -- " '
        next (literalEnd source i)
      else if c == 0x5B && BS.isPrefixOf glsl (BS.drop i source) then
        next (shaderEnd source (i + 6))
      else
        next (i + 1)


glsl :: BS.ByteString
glsl =
  BS.pack [ 0x5B, 0x67, 0x6C, 0x73, 0x6C, 0x7C ]     -- [glsl|


byte :: BS.ByteString -> Int -> Word8
byte source i =
  if i >= 0 && i < BS.length source then BS.index source i else 0


-- | the line and column of `to`, from those of `from`; a column is a character, not a byte
advance :: BS.ByteString -> Int -> Int -> Int -> Int -> (Int, Int)
advance source from to row col
  | from >= to || from >= BS.length source = (row, col)
  | otherwise =
      let c = BS.index source from
      in
      if c == 0x0A then advance source (from + 1) to (row + 1) 1
      else if c == 0x0D || (c >= 0x80 && c < 0xC0) then advance source (from + 1) to row col
      else advance source (from + 1) to row (col + 1)


lineEnd :: BS.ByteString -> Int -> Int
lineEnd source i =
  if i >= BS.length source || BS.index source i == 0x0A then i else lineEnd source (i + 1)


-- | after the `-}` that closes a comment; block comments nest. Nothing: it is not closed
commentEnd :: BS.ByteString -> Int -> Int -> Maybe Int
commentEnd source i depth
  | i >= BS.length source = Nothing
  | byte source i == 0x2D && byte source (i + 1) == 0x7D =
      if depth == 1 then Just (i + 2) else commentEnd source (i + 2) (depth - 1)
  | byte source i == 0x7B && byte source (i + 1) == 0x2D = commentEnd source (i + 2) (depth + 1)
  | otherwise = commentEnd source (i + 1) depth


-- | after the literal that begins with the quote at `i`
literalEnd :: BS.ByteString -> Int -> Int
literalEnd source i =
  let quote = byte source i
  in
  if quote == 0x22 && byte source (i + 1) == 0x22 && byte source (i + 2) == 0x22
    then tripleEnd source (i + 3)
    else quoteEnd source quote (i + 1)


-- | after the closing quote of a string or character literal (or at the end of its line, when it has none)
quoteEnd :: BS.ByteString -> Word8 -> Int -> Int
quoteEnd source quote i
  | i >= BS.length source = i
  | byte source i == 0x5C = quoteEnd source quote (i + 2)
  | byte source i == quote = i + 1
  | byte source i == 0x0A = i
  | otherwise = quoteEnd source quote (i + 1)


tripleEnd :: BS.ByteString -> Int -> Int
tripleEnd source i
  | i >= BS.length source = i
  | byte source i == 0x5C = tripleEnd source (i + 2)
  | byte source i == 0x22 && byte source (i + 1) == 0x22 && byte source (i + 2) == 0x22 = i + 3
  | otherwise = tripleEnd source (i + 1)


shaderEnd :: BS.ByteString -> Int -> Int
shaderEnd source i
  | i >= BS.length source = i
  | byte source i == 0x7C && byte source (i + 1) == 0x5D = i + 2
  | otherwise = shaderEnd source (i + 1)


-- | the comment whose `{-` is at `open`: where to read on, and what it is when it is, or begins like, a pragma. A pragma is
-- `{-#` or `{- #`, a word, the expression, `#` before the `-}`
comment :: BS.ByteString -> Int -> Int -> Int -> (Int, Maybe Found)
comment source open row col =
  let
    closed = commentEnd source (open + 2) 1
    end = maybe (BS.length source) id closed
    hash = skipWhile source (== 0x20) (open + 2)
    wordStart = skipWhile source isSpaceByte (hash + 1)
    wordEnd = skipWhile source isNameByte wordStart
    word = BS8.unpack (BS.take (wordEnd - wordStart) (BS.drop wordStart source))
    kind = lookup word [ ("EXPECT", Expect), ("EXPECT_CRASH", ExpectCrash), ("EXPECT_OUTPUT", ExpectOutput) ]

    hashEnd e =           -- a `#` before the `-}` that ends at `e`
      let close = backWhile source isSpaceByte (e - 3)
      in
      byte source (e - 2) == 0x2D && byte source (e - 1) == 0x7D && byte source close == 0x23 && close > hash

    separated =
      isSpaceByte (byte source wordEnd)
      || maybe False (\c -> hashEnd c && wordEnd == backWhile source isSpaceByte (c - 3)) closed

    pragma k c =
      let
        close = backWhile source isSpaceByte (c - 3)
        textStart = min close (skipWhile source isSpaceByte wordEnd)
        textStop = backWhile source isSpaceByte (close - 1) + 1
        (textRow, textCol) = advance source open textStart row col
      in
      Good (Pragma k row col textRow textCol (BS.take (textStop - textStart) (BS.drop textStart source)))

    bad why =
      (end, Just (Bad row why Nothing))
  in
  if byte source hash /= 0x23 then
    (end, Nothing)
  else if col /= 1 then                   -- not on the left margin: a pragma, else a plain comment
    ( end
    , case (kind, closed) of
        (Just k, Just c) | hashEnd c && separated -> Just (pragma k c)
        _ -> Nothing
    )
  else if not ("EXPECT" `List.isPrefixOf` map Char.toUpper word) then
    (end, Nothing)
  else
    case kind of
      Nothing ->
        bad ("`" ++ word ++ "` is not a pragma: write EXPECT, EXPECT_CRASH or EXPECT_OUTPUT")

      Just _ | not separated && wordEnd < BS.length source && maybe True (\c -> wordEnd < c - 2) closed ->
        bad ("a space is needed after " ++ word)

      Just k ->
        let
          AsCode codeEnd inLiteral _ = asCode source wordEnd False False
          empty c =             -- of the pragma's own text: a `--` in it can hide its `#-}` from the scan above
            let AsCode _ _ token = asCode (BS.take (backWhile source isSpaceByte (c - 3)) source) wordEnd False False
            in not token
          apart e why = (e, Just (Bad row why (Just (open, e))))        -- the writer's end is not the comment's
          cause literal = if inLiteral then literal else "a `{-` or `-}` in this pragma has no partner"
        in
        case (codeEnd, closed) of
          (Just e, Just c) | c < e ->
            apart e (cause "a `-}` in a string ends the comment early: write the text in two parts, \"-\" ++ \"}\"")

          (Just e, _) | closed /= Just e ->
            apart e (cause "a `{-` in a string opens a second comment: write the text in two parts, \"{\" ++ \"-\"")

          (_, Nothing) ->
            bad "this pragma is not finished: it needs `#-}` at its end"

          (_, Just c)
            | not (hashEnd c) -> bad "this comment ends at a `-}` with no `#` before it: a pragma ends with `#-}`"
            | empty c -> bad "this pragma has no expression"
            | otherwise -> (end, Just (pragma k c))


data AsCode =
  AsCode
    (Maybe Int)     -- after the first `#-}` that no literal or comment holds
    Bool            -- a literal before it holds `{-` or `-}`
    Bool            -- something besides comments and white space is before it


-- | from `i`, read as code and not as a comment, to where the writer of a pragma ends it
asCode :: BS.ByteString -> Int -> Bool -> Bool -> AsCode
asCode source i inLiteral token
  | i >= BS.length source = stop
  | c == 0x23 && byte source close == 0x2D && byte source (close + 1) == 0x7D = AsCode (Just (close + 2)) inLiteral token
  | c == 0x2D && d == 0x7D = stop                                   -- `-}` without `#`
  | c == 0x7B && d == 0x2D = maybe stop (\j -> asCode source j inLiteral token) (commentEnd source (i + 2) 1)
  | c == 0x2D && d == 0x2D = asCode source (lineEnd source i) inLiteral token
  | c == 0x22 || c == 0x27 =
      let
        j = literalEnd source i
        text = BS.take (j - i) (BS.drop i source)
        holds = BS.isInfixOf (ascii "{-") text || BS.isInfixOf (ascii "-}") text
      in
      asCode source j (inLiteral || holds) True
  | otherwise = asCode source (i + 1) inLiteral (token || not (isSpaceByte c || c == 0x09))
  where
    c = byte source i
    d = byte source (i + 1)
    close = skipWhile source isSpaceByte (i + 1)
    stop = AsCode Nothing inLiteral token


ascii :: String -> BS.ByteString
ascii =
  BU.fromString


isSpaceByte :: Word8 -> Bool
isSpaceByte c =
  c == 0x20 || c == 0x0A || c == 0x0D


isNameByte :: Word8 -> Bool
isNameByte c =
  (c >= 0x41 && c <= 0x5A) || (c >= 0x61 && c <= 0x7A) || (c >= 0x30 && c <= 0x39) || c == 0x5F


skipWhile :: BS.ByteString -> (Word8 -> Bool) -> Int -> Int
skipWhile source ok i =
  if i < BS.length source && ok (BS.index source i) then skipWhile source ok (i + 1) else i


backWhile :: BS.ByteString -> (Word8 -> Bool) -> Int -> Int
backWhile source ok i =
  if i >= 0 && ok (byte source i) then backWhile source ok (i - 1) else i



-- NAMES


-- | a beginning for the added names that no part of the source has
stem :: BS.ByteString -> String -> String
stem source base =
  if BS.isInfixOf (ascii base) source then stem source (base ++ "X") else base


-- | the name of the function of the n-th EXPECT pragma (from 1) of a source
valueName :: BS.ByteString -> Int -> String
valueName source n =
  stem source "fmnExpect" ++ show n


name_ :: String -> N.Name
name_ text =
  N.fromString (S.fromChars text)


moduleName :: String -> Module.Name
moduleName text =
  Module.fromString (S.fromChars text)


debugPrefix :: BS.ByteString -> Module.Prefix
debugPrefix source =
  Module.toPrefix (moduleName (stem source "FmnExpectDebug"))



-- INJECT


hasExpectations :: BS.ByteString -> Bool
hasExpectations source =
  any isExpect (find source)


isExpect :: Pragma -> Bool
isExpect p =
  case _kind p of
    Expect -> True
    _ -> False


data Added =
  Added
    { _name :: N.Name
    , _value :: A.Located Src.Value
    , _usedRange :: Bool
    }


-- | the module with one function for each EXPECT pragma of its source, exported. `range`: a .fmn module, where `..` is an
-- operator; `elm`: the Elm mode of a .elm module
inject :: Bool -> Bool -> BS.ByteString -> Src.Module -> IO (Either E.Error Src.Module)
inject range elm source modul =
  if not (hasExpectations source)
    then return (Right modul)
    else fmap (fmap (extend source modul)) (definitions range elm False source)


-- | the module of `inject` with each added function replaced by `if <expression> then [] else []`
checkOnly :: Bool -> Bool -> BS.ByteString -> Src.Module -> IO (Either E.Error Src.Module)
checkOnly range elm source (Src.Module header exports docs imports values unions aliases binops effects) =
  do  result <- definitions range elm True source
      return (fmap replaced result)
  where
    replaced added =
      Src.Module header exports docs imports (map (replace added) values) unions aliases binops effects

    replace added value@(A.At _ (Src.Value (A.At _ name) _ _ _)) =
      case [ _value a | a <- added, _name a == name ] of
        new : _ -> new
        [] -> value


definitions :: Bool -> Bool -> Bool -> BS.ByteString -> IO (Either E.Error [Added])
definitions range elm checking source =
  go 1 (filter isExpect (find source))
  where
    lineCount = 1 + length (BS8.lines source)

    go n pragmas =
      case pragmas of
        [] -> return (Right [])
        p : rest ->
          do  first <- define range elm checking source (name_ (valueName source n)) (lineCount + n) p
              case first of
                Left err -> return (Left (E.ParseError err))
                Right added ->
                  do  others <- go (n + 1) rest
                      return (fmap (added :) others)


-- | `text`, read as an expression at this line and column
parseAt :: Bool -> Bool -> Int -> Int -> BS.ByteString -> IO (Either E.Module (Src.Expr, Bool))
parseAt range elm row col text =
  let
    padded =
      BS.concat [ BS.replicate (row - 1) 0x0A, BS.replicate (col - 1) 0x20, text ]

    definition = name_ "EXPECT"

    parser :: P.Parser E.Module Src.Expr
    parser =
      P.specialize (\problem cur -> E.Declarations (E.DeclDef definition (E.DeclDefBody problem cur) cur) cur) $
        do  Space.chomp E.Space
            (expr, _) <- Expression.expression
            return expr
  in
  P.fromByteString (RangeSugar.withFirmiana range (ElmStrict.withMode elm parser)) E.ModuleBadEnd padded


define :: Bool -> Bool -> Bool -> BS.ByteString -> N.Name -> Int -> Pragma -> IO (Either E.Module Added)
define range elm checking source name synthetic p =
  do  written <- parseAt range elm (_row p) (_col p) (_text p)
      opening <- parseAt False False (_line p) (_open p) (BU.fromString "()")
      case (written, opening) of
        (Left err, _) -> return (Left err)
        (_, Left err) -> return (Left err)
        (Right (expr@(A.At (A.Region _ end) _), used), Right (A.At (A.Region start _) _, _)) ->
          do  let (code, arguments) = template source checking expr
              wrapper <- parseAt False False synthetic 1 (BU.fromString code)
              return (fmap (\(added, _) -> build (A.Region start end) used added arguments) wrapper)
  where
    build region used wrapper arguments =
      let body = fill region wrapper arguments
      in
      Added name (A.At region (Src.Value (A.At region name) [ A.At region Src.PUnit ] body Nothing)) used


-- | the added code and the expressions that take the place of its `()`
template :: BS.ByteString -> Bool -> Src.Expr -> (String, [Src.Expr])
template source checking expr =
  let
    a = stem source "fmnExpectLeft"
    b = stem source "fmnExpectRight"
    debug = stem source "FmnExpectDebug" ++ ".toString "
  in
  if checking then
    ( "if () then [] else []", [ expr ] )
  else
    case sides expr of
      Just (left, op, right) ->
        ( "(\\" ++ a ++ " " ++ b ++ " -> if " ++ a ++ " " ++ op ++ " " ++ b ++ " then [] else [ " ++ debug ++ a ++ ", "
            ++ debug ++ b ++ " ]) () ()"
        , [ left, right ]
        )

      Nothing ->
        ( "(\\" ++ a ++ " -> if " ++ a ++ " then [] else [ " ++ debug ++ "() ]) ()", [ expr ] )


-- | the added code with the expressions in it. The `if` of the check form gets the region of the pragma, which its report shows
fill :: A.Region -> Src.Expr -> [Src.Expr] -> Src.Expr
fill pragmaRegion wrapper@(A.At region code) arguments =
  case (code, arguments) of
    (Src.Call function _, _) -> A.At region (Src.Call function arguments)
    (Src.If [ (_, yes) ] no, [ condition ]) -> A.At pragmaRegion (Src.If [ (condition, yes) ] no)
    _ -> wrapper


-- | the two sides and the operator, when the outermost operator of the expression is a comparison: exactly one comparison
-- operator and none that binds less (`&&`, `||`, `<|`, `|>`)
sides :: Src.Expr -> Maybe (Src.Expr, String, Src.Expr)
sides (A.At region expr) =
  case expr of
    Src.Binops ops final ->
      let
        operators = map (\(_, A.At _ op) -> op) ops
        comparisons =
          [ (i, text) | (i, op) <- zip [ 0 .. length operators - 1 ] operators, text <- comparisonOps, op == op_ text ]
      in
      case comparisons of
        [ (i, text) ] | not (any (`elem` looserOps) operators) ->
          Just (chain region (take i ops) (fst (ops !! i)), text, chain region (drop (i + 1) ops) final)

        _ -> Nothing

    _ ->
      Nothing


-- | a part of a chain of operators, with the region of its terms
chain :: A.Region -> [(Src.Expr, A.Located Op.Name)] -> Src.Expr -> Src.Expr
chain _ ops final@(A.At (A.Region _ end) _) =
  case ops of
    [] -> final
    (A.At (A.Region start _) _, _) : _ -> A.At (A.Region start end) (Src.Binops ops final)


op_ :: String -> Op.Name
op_ text =
  Op.fromString (S.fromChars text)


comparisonOps :: [String]
comparisonOps =
  [ "==", "/=", "<", ">", "<=", ">=" ]


looserOps :: [Op.Name]
looserOps =
  List.map op_ [ "&&", "||", "<|", "|>" ]


extend :: BS.ByteString -> Src.Module -> [Added] -> Src.Module
extend source (Src.Module header (A.At exportsRegion exports) docs imports values unions aliases binops effects) added =
  let
    exports' =
      case exports of
        Src.Open -> Src.Open
        Src.Explicit exposed -> Src.Explicit (exposed ++ map (\a -> Src.Lower (A.At A.zero (_name a))) added)

    debugImport =
      Src.Import (A.At A.zero (moduleName "Debug")) (Just (debugPrefix source)) (Src.Explicit [])

    hasRange =
      any (\(Src.Import _ alias _) -> alias == Just RangeImport.prefix) imports

    modul =
      Src.Module header (A.At exportsRegion exports') docs (imports ++ [ debugImport ]) (values ++ map _value added) unions aliases
        binops effects
  in
  if any _usedRange added && not hasRange
    then RangeImport.add modul
    else modul
