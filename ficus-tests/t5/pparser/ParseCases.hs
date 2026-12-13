{-# OPTIONS_GHC -fno-full-laziness -fno-cse #-}
module ParseCases where

-- The pilot P-parser: the parser, on whole modules as they are and changed so that they have errors. Written once, in Haskell; t5
-- translates it with the compiler's modules. Both programs print the whole syntax tree, or the whole text of the error.
--
-- T5_PARSE is "what list". what:
--   cases   every case of the list; the tree of a changed module is printed as a checksum
--   trees   the same with every tree in full, to look at a difference
--   js-cases, js-trees   the same without the checks that only a build to C makes (Ficus.Flags.ficusChecks)
--   N       read every module, then parse all of them N times (0: only read) and count the nodes of the trees, for the time
--   pN      the same without a walk over the trees
--
-- A line of the list: "m FILE", the module that the lines after it change, or "v MODE NAME OFFSET LENGTH HEX": LENGTH bytes at
-- OFFSET replaced by the bytes HEX ("-": none). MODE: e a .elm file (Elm 0.19.3's syntax only, with the hint for Ficus syntax),
-- f a .fic file, o a module of the overlay, c the package elm/core, k another package with kernel code.

import Data.Word (Word8)
import qualified Data.ByteString as BS
import qualified Data.Char as Char
import qualified Data.List as List
import qualified System.Environment as Env

import qualified AST.Prim.Module as Module
import qualified AST.Prim.Name as N
import qualified AST.Prim.Operator as Op
import qualified AST.Prim.TypeName as T
import qualified AST.Prim.TypeVar as TV
import qualified AST.Source as Src
import qualified Bytes.Cursor as Cursor
import qualified Data.Utf8 as Utf8
import qualified Elm.Package as Pkg
import qualified Elm.String as ES
import qualified Ficus.ElmStrict as ElmStrict
import qualified Ficus.Flags as Flags
import qualified File
import qualified Parse.Module as Parse
import qualified Parse.Primitives as P
import qualified Reporting.Annotation as A
import qualified Reporting.Doc as Doc
import qualified Reporting.Error.OddChar as OddChar
import qualified Reporting.Error.Syntax as E
import qualified Reporting.Render.Code as Code
import qualified Reporting.Report as Report
import qualified String as S


run :: IO ()
run =
  do  setting <- Env.lookupEnv "T5_PARSE"
      case fmap words setting of
        Just [what, list] ->
          do  Flags.setKeepModules (not (List.isPrefixOf "js-" what))        -- before the first parse: it is read once
              text <- readFile list
              if List.isSuffixOf "cases" what || List.isSuffixOf "trees" what
                then cases (List.isSuffixOf "trees" what) (lines text) BS.empty 0 0
                else
                  do  sources <- readAll (lines text) []
                      rounds (count (dropWhile (== 'p') what)) (List.isPrefixOf "p" what) sources (0, 0)
        _ ->
          putStrLn "T5_PARSE is not set"


count :: String -> Int
count =
  List.foldl' (\n c -> 10 * n + Char.ord c - 48) 0



-- CASES


cases :: Bool -> [String] -> BS.ByteString -> Int -> Int -> IO ()
cases full list source good bad =
  case list of
    [] ->
      putStrLn ("all: " ++ show good ++ " good, " ++ show bad ++ " errors")

    line : rest ->
      case words line of
        ["m", path] ->
          do  new <- File.readUtf8 path
              putStrLn ("module " ++ path)
              cases full rest new good bad

        ["v", mode, name, offset, size, hex] ->
          do  let whole = hex == "-" && size == "0"
              let text = if whole then source else changed (count offset) (count size) (bytesOf hex) source
              ok <- oneCase (full || whole) mode name text
              if ok then cases full rest source (good + 1) bad else cases full rest source good (bad + 1)

        _ ->
          do  putStrLn ("? " ++ line)
              cases full rest source good bad


changed :: Int -> Int -> BS.ByteString -> BS.ByteString -> BS.ByteString
changed offset size new source =
  BS.concat [ BS.take offset source, new, BS.drop (offset + size) source ]


bytesOf :: String -> BS.ByteString
bytesOf hex =
  if hex == "-" then BS.empty else BS.pack (pairs hex)


pairs :: String -> [Word8]
pairs hex =
  case hex of
    a : b : rest -> fromIntegral (16 * digit a + digit b) : pairs rest
    _ -> []


digit :: Char -> Int
digit c =
  if c <= '9' then Char.ord c - 48 else Char.ord c - 87


parse :: String -> BS.ByteString -> IO (Either E.Error Src.Module)
parse mode source =
  case mode of
    "e" -> ElmStrict.parse False True Parse.Application source
    "f" -> ElmStrict.parse True False Parse.Application source
    "c" -> ElmStrict.parse False False (Parse.Package Pkg.core) source
    "k" -> ElmStrict.parse False False (Parse.Package Pkg.virtualDom) source
    _ -> ElmStrict.parse False False Parse.Application source


oneCase :: Bool -> String -> String -> BS.ByteString -> IO Bool
oneCase full mode name source =
  do  parsed <- parse mode source
      case parsed of
        Right modul ->
          do  let pieces = showModule modul []
              putStrLn (mode ++ " " ++ name ++ (if full then "\n" ++ concat pieces else " " ++ summary pieces))
              return True

        Left err ->
          do  let code = Code.toSource source
              putStrLn (mode ++ " " ++ name ++ " error " ++ showReport (OddChar.explain code (E.toReport code err)))
              return False


showReport :: Report.Report -> String
showReport (Report.Report title region suggestions message) =
  title ++ " " ++ showRegion region ++ " " ++ List.intercalate "," suggestions ++ "\n" ++ Doc.toString message


summary :: [String] -> String
summary pieces =
  show (length pieces) ++ " #" ++ show (List.foldl' (List.foldl' (\h c -> (h * 131 + Char.ord c) `mod` 2305843009213693951)) 7 pieces)



-- TIME


readAll :: [String] -> [(String, BS.ByteString)] -> IO [(String, BS.ByteString)]
readAll list done =
  case list of
    [] ->
      return (reverse done)

    line : rest ->
      case words line of
        ["m", path] ->
          do  source <- File.readUtf8 path
              readAll rest ((if List.isSuffixOf ".fic" path then "f" else "e", source) : done)

        _ ->
          readAll rest done


rounds :: Int -> Bool -> [(String, BS.ByteString)] -> (Int, Int) -> IO ()
rounds n plain sources (good, nodes) =
  if n <= 0 then putStrLn (show good ++ " " ++ show nodes) else
  do  next <- allOnce plain sources good nodes
      rounds (n - 1) plain sources next


allOnce :: Bool -> [(String, BS.ByteString)] -> Int -> Int -> IO (Int, Int)
allOnce plain sources good nodes =
  case sources of
    [] ->
      return (good, nodes)

    (mode, source) : rest ->
      do  parsed <- parse mode source
          case parsed of
            Right modul ->
              let more = if plain then List.length (Src._values modul) else size modul
              in more `seq` allOnce plain rest (good + 1) (nodes + more)

            Left _ ->
              allOnce plain rest good nodes



-- SHOWING: the pieces of the text, before the pieces that follow


type Shown = [String] -> [String]


showCursor :: Cursor.Cursor -> String
showCursor c =
  let (row, col) = A.toEditorRowCol c in show row ++ ":" ++ show col


showRegion :: A.Region -> String
showRegion (A.Region a b) =
  showCursor a ++ "-" ++ showCursor b


many :: (a -> [String] -> [String]) -> [a] -> [String] -> [String]
many shown xs rest =
  "[" : manyHelp shown xs ("]" : rest)


manyHelp :: (a -> [String] -> [String]) -> [a] -> [String] -> [String]
manyHelp shown xs rest =
  case xs of
    [] -> rest
    x : others -> shown x ("," : manyHelp shown others rest)


name_ :: A.Located N.Name -> [String] -> [String]
name_ (A.At r name) rest =
  N.toChars name : "@" : showRegion r : rest


typeName :: A.Located T.Name -> [String] -> [String]
typeName (A.At r name) rest =
  T.nameToChars name : "@" : showRegion r : rest


typeVar :: A.Located TV.Var -> [String] -> [String]
typeVar (A.At r name) rest =
  TV.varToChars name : "@" : showRegion r : rest


showModule :: Src.Module -> [String] -> [String]
showModule (Src.Module name (A.At exportsAt exports) docs imports values unions aliases infixes effects) rest =
  let
    nameText = case name of { Nothing -> "no name"; Just (A.At r n) -> Module.toChars n ++ "@" ++ showRegion r }
  in
  "module " : nameText : " exposing " : showRegion exportsAt : exposing exports
    (documents docs
      (manyHelp import_ imports
        ("\nvalues " : manyHelp value values
          ("\nunions " : manyHelp union unions
            ("\naliases " : manyHelp alias aliases
              ("\ninfixes " : manyHelp infix_ infixes
                ("\neffects " : effect effects rest)))))))


exposing :: Src.Exposing -> [String] -> [String]
exposing e rest =
  case e of
    Src.Open -> "(..)" : rest
    Src.Explicit names -> many exposed names rest


exposed :: Src.Exposed -> [String] -> [String]
exposed e rest =
  case e of
    Src.Lower name -> name_ name rest
    Src.Upper name Src.Private -> typeName name rest
    Src.Upper name (Src.Public r) -> typeName name ("(..)" : showRegion r : rest)
    Src.Operator r op -> "(" : Op.toChars op : ")" : showRegion r : rest


documents :: Src.Docs -> [String] -> [String]
documents docs rest =
  case docs of
    Src.NoDocs r -> "\nno docs " : showRegion r : rest
    Src.YesDocs whole values types ->
      "\ndocs " : comment whole
        (many (\(n, c) more -> N.toChars n : " " : comment c more) values
          (many (\(n, c) more -> T.nameToChars n : " " : comment c more) types rest))


-- where it is and what it says
comment :: Src.Comment -> [String] -> [String]
comment (Src.Comment (P.Snippet anchor pos end cursor)) rest =
  let text = P.sliceBytes anchor pos end in
  showCursor cursor : "+" : show (BS.length text) : "#" : show (checksum (BS.foldr (:) [] text)) : rest


checksum :: [Word8] -> Int
checksum =
  List.foldl' (\h w -> (h * 131 + fromIntegral w) `mod` 2305843009213693951) 7


import_ :: Src.Import -> [String] -> [String]
import_ (Src.Import (A.At r name) as_ names) rest =
  "\nimport " : Module.toChars name : "@" : showRegion r : " as " : maybe "-" Module.prefixToChars as_ : " exposing " : exposing names rest


value :: A.Located Src.Value -> [String] -> [String]
value (A.At r (Src.Value name args body tipe)) rest =
  "\n" : showRegion r : " " : name_ name (annotation tipe (many pattern args (" = " : expr body rest)))


annotation :: Maybe Src.Type -> [String] -> [String]
annotation tipe rest =
  case tipe of
    Nothing -> rest
    Just t -> " : " : type_ t rest


union :: A.Located Src.Union -> [String] -> [String]
union (A.At r (Src.Union name vars ctors)) rest =
  "\n" : showRegion r : " " : typeName name (many typeVar vars (" = " : many (\(c, args) more -> name_ c (many type_ args more)) ctors rest))


alias :: A.Located Src.Alias -> [String] -> [String]
alias (A.At r (Src.Alias name vars tipe)) rest =
  "\n" : showRegion r : " " : typeName name (many typeVar vars (" = " : type_ tipe rest))


infix_ :: A.Located Src.Infix -> [String] -> [String]
infix_ (A.At r (Src.Infix op associativity (Op.Precedence n) name)) rest =
  let side = case associativity of { Op.Left -> "left"; Op.Non -> "non"; Op.Right -> "right" }
  in showRegion r : Op.toChars op : side : show n : N.toChars name : rest


effect :: Src.Effects -> [String] -> [String]
effect effects rest =
  case effects of
    Src.NoEffects -> "none\n" : rest
    Src.Ports ports -> manyHelp (\(Src.Port name tipe) more -> name_ name (" : " : type_ tipe more)) ports ("\n" : rest)
    Src.Manager r manager ->
      showRegion r :
      case manager of
        Src.Cmd c -> " cmd " : typeName c ("\n" : rest)
        Src.Sub s -> " sub " : typeName s ("\n" : rest)
        Src.Fx c s -> " fx " : typeName c (" " : typeName s ("\n" : rest))


expr :: Src.Expr -> [String] -> [String]
expr (A.At r e) rest =
  showRegion r : " " :
  case e of
    Src.Chr c -> "chr " : escaped c : rest
    Src.Str s -> "str \"" : ES.toChars s : "\"" : rest
    Src.Int n -> "int " : show n : rest
    Src.Float f -> "float " : Utf8.toChars f : rest
    Src.Var kind n -> varKind kind : N.toChars n : rest
    Src.VarQual kind home n -> varKind kind : Module.prefixToChars home : "." : N.toChars n : rest
    Src.List es -> "list" : many expr es rest
    Src.Op op -> "op " : Op.toChars op : rest
    Src.Negate a -> "neg(" : expr a (")" : rest)
    Src.Binops ops a -> "binops" : many (\(x, A.At at op) more -> expr x (" " : Op.toChars op : "@" : showRegion at : more)) ops (expr a rest)
    Src.Lambda args body -> "\\" : many pattern args ("->(" : expr body (")" : rest))
    Src.Call f args -> "call(" : expr f (")" : many expr args rest)
    Src.If branches final -> "if" : many (\(a, b) more -> expr a (" then " : expr b more)) branches (" else(" : expr final (")" : rest))
    Src.Let defs body -> "let" : many def defs (" in(" : expr body (")" : rest))
    Src.Case a branches -> "case(" : expr a (")" : many (\(p, b) more -> pattern p (" -> " : expr b more)) branches rest)
    Src.Accessor n -> "." : N.toChars n : rest
    Src.Access a n -> "access(" : expr a (")." : name_ n rest)
    Src.Update n fields -> "update " : name_ n (many field fields rest)
    Src.Record fields -> "record" : many field fields rest
    Src.Unit -> "()" : rest
    Src.Tuple a b cs -> "tuple(" : expr a ("," : expr b ("," : manyHelp expr cs (")" : rest)))
    Src.Shader _ _ -> "shader" : rest


escaped :: Char -> String
escaped c =
  show (Char.ord c)


varKind :: Src.VarType -> String
varKind kind =
  case kind of
    Src.LowVar -> "low "
    Src.CapVar -> "cap "


field :: (A.Located N.Name, Src.Expr) -> [String] -> [String]
field (n, e) rest =
  name_ n (" = " : expr e rest)


def :: A.Located Src.Def -> [String] -> [String]
def (A.At r d) rest =
  showRegion r : " " :
  case d of
    Src.Define name args body tipe -> name_ name (annotation tipe (many pattern args (" = " : expr body rest)))
    Src.Destruct p body -> pattern p (" = " : expr body rest)


pattern :: Src.Pattern -> [String] -> [String]
pattern (A.At r p) rest =
  showRegion r : " " :
  case p of
    Src.PAnything -> "_" : rest
    Src.PVar n -> N.toChars n : rest
    Src.PRecord ns -> "record" : many name_ ns rest
    Src.PAlias a n -> "(" : pattern a (" as " : name_ n (")" : rest))
    Src.PUnit -> "()" : rest
    Src.PTuple a b cs -> "tuple(" : pattern a ("," : pattern b ("," : manyHelp pattern cs (")" : rest)))
    Src.PCtor at n ps -> N.toChars n : "@" : showRegion at : many pattern ps rest
    Src.PCtorQual at home n ps -> Module.prefixToChars home : "." : N.toChars n : "@" : showRegion at : many pattern ps rest
    Src.PList ps -> many pattern ps rest
    Src.PCons a b -> "cons(" : pattern a (" " : pattern b (")" : rest))
    Src.PChr c -> "chr " : escaped c : rest
    Src.PStr s -> "str \"" : ES.toChars s : "\"" : rest
    Src.PInt n -> "int " : show n : rest


type_ :: Src.Type -> [String] -> [String]
type_ (A.At r t) rest =
  showRegion r : " " :
  case t of
    Src.TLambda a b -> "(" : type_ a (" -> " : type_ b (")" : rest))
    Src.TVar x -> TV.varToChars x : rest
    Src.TType at n ts -> T.nameToChars n : "@" : showRegion at : many type_ ts rest
    Src.TTypeQual at home n ts -> Module.prefixToChars home : "." : T.nameToChars n : "@" : showRegion at : many type_ ts rest
    Src.TRecord fields ext -> "{" : maybe ("-" :) typeVar ext ("|" : manyHelp (\(n, a) more -> name_ n (" : " : type_ a more)) fields ("}" : rest))
    Src.TUnit -> "()" : rest
    Src.TTuple a b cs -> "tuple(" : type_ a ("," : type_ b ("," : manyHelp type_ cs (")" : rest)))



-- COUNTING: every node of a tree, so that all of it is computed


size :: Src.Module -> Int
size (Src.Module _ _ _ imports values unions aliases infixes _) =
  length imports + length infixes
  + sumOf (\(A.At _ (Src.Value _ args body tipe)) -> sumOf patternSize args + exprSize body + maybe 0 typeSize tipe) values
  + sumOf (\(A.At _ (Src.Union _ vars ctors)) -> length vars + sumOf (\(_, args) -> sumOf typeSize args) ctors) unions
  + sumOf (\(A.At _ (Src.Alias _ vars tipe)) -> length vars + typeSize tipe) aliases


sumOf :: (a -> Int) -> [a] -> Int
sumOf f =
  List.foldl' (\n x -> n + f x) 1


exprSize :: Src.Expr -> Int
exprSize (A.At _ e) =
  case e of
    Src.List es -> sumOf exprSize es
    Src.Negate a -> 1 + exprSize a
    Src.Binops ops a -> sumOf (\(x, _) -> exprSize x) ops + exprSize a
    Src.Lambda args body -> sumOf patternSize args + exprSize body
    Src.Call f args -> exprSize f + sumOf exprSize args
    Src.If branches final -> sumOf (\(a, b) -> exprSize a + exprSize b) branches + exprSize final
    Src.Let defs body -> sumOf (defSize . A.toValue) defs + exprSize body
    Src.Case a branches -> exprSize a + sumOf (\(p, b) -> patternSize p + exprSize b) branches
    Src.Access a _ -> 1 + exprSize a
    Src.Update _ fields -> sumOf (\(_, a) -> exprSize a) fields
    Src.Record fields -> sumOf (\(_, a) -> exprSize a) fields
    Src.Tuple a b cs -> exprSize a + exprSize b + sumOf exprSize cs
    _ -> 1


defSize :: Src.Def -> Int
defSize d =
  case d of
    Src.Define _ args body tipe -> sumOf patternSize args + exprSize body + maybe 0 typeSize tipe
    Src.Destruct p body -> patternSize p + exprSize body


patternSize :: Src.Pattern -> Int
patternSize (A.At _ p) =
  case p of
    Src.PRecord ns -> length ns
    Src.PAlias a _ -> 1 + patternSize a
    Src.PTuple a b cs -> patternSize a + patternSize b + sumOf patternSize cs
    Src.PCtor _ _ ps -> sumOf patternSize ps
    Src.PCtorQual _ _ _ ps -> sumOf patternSize ps
    Src.PList ps -> sumOf patternSize ps
    Src.PCons a b -> 1 + patternSize a + patternSize b
    _ -> 1


typeSize :: Src.Type -> Int
typeSize (A.At _ t) =
  case t of
    Src.TLambda a b -> 1 + typeSize a + typeSize b
    Src.TType _ _ ts -> sumOf typeSize ts
    Src.TTypeQual _ _ _ ts -> sumOf typeSize ts
    Src.TRecord fields _ -> sumOf (\(_, a) -> typeSize a) fields
    Src.TTuple a b cs -> typeSize a + typeSize b + sumOf typeSize cs
    _ -> 1
