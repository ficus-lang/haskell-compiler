{-# OPTIONS_GHC -Wall #-}
-- EXPECT-1 (docs/notes/EXPECT-1.md): the pragmas `{-# EXPECT expression #-}`, also in the spelling `{- # EXPECT expression # -}`
-- that elm-format writes.
--
-- A pragma is a block comment that is not inside another comment or a literal. `fmn make` does not read them: only the builds of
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
  walk source 0 1 1 []


walk :: BS.ByteString -> Int -> Int -> Int -> [Pragma] -> [Pragma]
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
          j = commentEnd source (i + 2) 1
          (row', col') = advance source i j row col
          more = case pragma source i j row col of
                   Just p -> p : found
                   Nothing -> found
        in
        walk source j row' col' more
      else if c == 0x22 then                                       -- "
        if byte source (i + 1) == 0x22 && byte source (i + 2) == 0x22
          then next (tripleEnd source (i + 3))
          else next (quoteEnd source 0x22 (i + 1))
      else if c == 0x27 then                                       -- '
        next (quoteEnd source 0x27 (i + 1))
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


-- | after the `-}` that closes a comment; block comments nest
commentEnd :: BS.ByteString -> Int -> Int -> Int
commentEnd source i depth
  | i >= BS.length source = i
  | byte source i == 0x2D && byte source (i + 1) == 0x7D =
      if depth == 1 then i + 2 else commentEnd source (i + 2) (depth - 1)
  | byte source i == 0x7B && byte source (i + 1) == 0x2D = commentEnd source (i + 2) (depth + 1)
  | otherwise = commentEnd source (i + 1) depth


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


-- | is the comment from `open` to `end` (after its `-}`) a pragma? `{-#` or `{- #`, a word, the expression, `#` before the `-}`
pragma :: BS.ByteString -> Int -> Int -> Int -> Int -> Maybe Pragma
pragma source open end row col =
  let
    hash = skipWhile source (== 0x20) (open + 2)
    close = backWhile source isSpaceByte (end - 3)
    wordStart = skipWhile source isSpaceByte (hash + 1)
    wordEnd = skipWhile source isWordByte wordStart
    word = BS.take (wordEnd - wordStart) (BS.drop wordStart source)
    textStart = min close (skipWhile source isSpaceByte wordEnd)
    textStop = backWhile source isSpaceByte (close - 1) + 1
    (textRow, textCol) = advance source open textStart row col
    make kind = Just (Pragma kind row col textRow textCol (BS.take (textStop - textStart) (BS.drop textStart source)))
  in
  if byte source (end - 2) /= 0x2D || byte source (end - 1) /= 0x7D then Nothing
  else if byte source hash /= 0x23 || byte source close /= 0x23 || close <= hash then Nothing
  else if not (isSpaceByte (byte source wordEnd) || wordEnd == close) then Nothing
  else if word == ascii "EXPECT" then make Expect
  else if word == ascii "EXPECT_CRASH" then make ExpectCrash
  else if word == ascii "EXPECT_OUTPUT" then make ExpectOutput
  else Nothing


ascii :: String -> BS.ByteString
ascii =
  BU.fromString


isSpaceByte :: Word8 -> Bool
isSpaceByte c =
  c == 0x20 || c == 0x0A || c == 0x0D


isWordByte :: Word8 -> Bool
isWordByte c =
  (c >= 0x41 && c <= 0x5A) || c == 0x5F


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
