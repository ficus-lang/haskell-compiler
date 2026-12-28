{-# OPTIONS_GHC -Wall #-}
-- EXPECT-1 (docs/notes/EXPECT-1.md): the pragmas `{-# EXPECT expression #-}`, also in the spelling `{- # EXPECT expression # -}`
-- that elm-format writes.
--
-- A pragma is a block comment that is not inside another comment or a literal. `fmn make` does not read them: only the builds of
-- `fmn test` (Build.parseFor, told by the environment variable `variable`) add to each module, after parsing, one function per
-- EXPECT pragma:
--
--     fmnExpect1 () = if <expression> then [] else [ Debug.toString <left>, Debug.toString <right> ]    -- a comparison
--     fmnExpect1 () = if <expression> then [] else [ Debug.toString () ]                               -- anything else
--
-- The expression is parsed from a copy of its text put at its own line and column, so every report of the compiler points at the
-- pragma. `checkOnly` is the same module without the Debug.toString calls: the form whose errors are shown.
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
    make kind = Just (Pragma kind row textRow textCol (BS.take (textStop - textStart) (BS.drop textStart source)))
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
    { _value :: A.Located Src.Value
    , _name :: N.Name
    , _usedRange :: Bool
    }


-- | the module with one function for each EXPECT pragma of its source, exported. `range`: a .fmn module, where `..` is an
-- operator; `elm`: the Elm mode of a .elm module
inject :: Bool -> Bool -> BS.ByteString -> Src.Module -> IO (Either E.Error Src.Module)
inject range elm source modul =
  case filter isExpect (find source) of
    [] -> return (Right modul)
    pragmas -> injectAll range elm source modul 1 pragmas []


injectAll :: Bool -> Bool -> BS.ByteString -> Src.Module -> Int -> [Pragma] -> [Added] -> IO (Either E.Error Src.Module)
injectAll range elm source modul n pragmas done =
  case pragmas of
    [] -> return (Right (extend source modul (reverse done)))
    p : rest ->
      do  result <- parseExpression range elm p
          case result of
            Left err -> return (Left (E.ParseError err))
            Right (expr, used) ->
              let added = define source (name_ (valueName source n)) expr used
              in injectAll range elm source modul (n + 1) rest (added : done)


parseExpression :: Bool -> Bool -> Pragma -> IO (Either E.Module (Src.Expr, Bool))
parseExpression range elm p =
  let
    padded =
      BS.concat [ BS.replicate (_row p - 1) 0x0A, BS.replicate (_col p - 1) 0x20, _text p ]

    definition = name_ "EXPECT"

    parser :: P.Parser E.Module Src.Expr
    parser =
      P.specialize (\problem cur -> E.Declarations (E.DeclDef definition (E.DeclDefBody problem cur) cur) cur) $
        do  Space.chomp E.Space
            (expr, _) <- Expression.expression
            return expr
  in
  P.fromByteString (RangeSugar.withFirmiana range (ElmStrict.withMode elm parser)) E.ModuleBadEnd padded


define :: BS.ByteString -> N.Name -> Src.Expr -> Bool -> Added
define source name expr@(A.At region _) used =
  let
    at = A.At region

    toString argument@(A.At argRegion _) =
      A.At argRegion (Src.Call (A.At argRegion (Src.VarQual Src.LowVar (debugPrefix source) (name_ "toString"))) [ argument ])

    failure =
      case sides expr of
        Just (left, right) -> [ toString left, toString right ]
        Nothing -> [ toString (at Src.Unit) ]

    body = at (Src.If [ (expr, at (Src.List [])) ] (at (Src.List failure)))
  in
  Added (at (Src.Value (at name) [ at Src.PUnit ] body Nothing)) name used


-- | the two sides, when the outermost operator of the expression is a comparison: exactly one comparison operator and none that
-- binds less (`&&`, `||`, `<|`, `|>`)
sides :: Src.Expr -> Maybe (Src.Expr, Src.Expr)
sides (A.At region expr) =
  case expr of
    Src.Binops ops final ->
      let
        operators = map (\(_, A.At _ op) -> op) ops
        comparisons = [ i | (i, op) <- zip [ 0 .. length operators - 1 ] operators, op `elem` comparisonOps ]
      in
      case comparisons of
        [ i ] | not (any (`elem` looserOps) operators) ->
          Just (chain region (take i ops) (fst (ops !! i)), chain region (drop (i + 1) ops) final)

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


comparisonOps :: [Op.Name]
comparisonOps =
  List.map op_ [ "==", "/=", "<", ">", "<=", ">=" ]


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


-- | the module with the added functions reduced to `if <expression> then [] else []`
checkOnly :: BS.ByteString -> Src.Module -> Src.Module
checkOnly source (Src.Module header exports docs imports values unions aliases binops effects) =
  let
    added = [ name_ (valueName source n) | n <- [ 1 .. length (filter isExpect (find source)) ] ]

    reduce located@(A.At region (Src.Value name@(A.At _ text) args (A.At bodyRegion body) annotation)) =
      case body of
        Src.If [ (condition, yes) ] (A.At noRegion _) | text `elem` added ->
          A.At region (Src.Value name args (A.At bodyRegion (Src.If [ (condition, yes) ] (A.At noRegion (Src.List [])))) annotation)

        _ ->
          located
  in
  Src.Module header exports docs imports (map reduce values) unions aliases binops effects
