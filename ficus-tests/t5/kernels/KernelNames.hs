{-# LANGUAGE QuasiQuotes #-}
module KernelNames where

-- String, Data.Utf8, AST.Prim.*: the texts of the compiler.

import Data.Word (Word8)
import qualified Data.ByteString as BS
import qualified Data.List as List
import qualified Data.Map as Map
import qualified Data.Set as Set

import qualified AST.Prim.Module as Module
import qualified AST.Prim.Name as N
import qualified AST.Prim.Operator as Op
import qualified AST.Prim.TypeName as T
import qualified AST.Prim.TypeVar as Var
import qualified Bytes.Decode as D
import qualified Bytes.Encode as E
import qualified Data.Utf8 as Utf8
import qualified KernelShow as Show
import qualified Parse.Primitives as P
import qualified String as S


strings :: [S.String]
strings =
  map S.fromChars Show.texts


utf8s :: [Utf8.Utf8 ()]
utf8s =
  map Utf8.fromChars Show.texts


-- | what is in the buffer from one index to another
within :: BS.ByteString -> Int -> Int -> (P.Pos -> P.Pos -> IO a) -> IO (Maybe a)
within buffer start end act =
  do  result <- P.fromByteString (slicer start end act) (\_ -> ()) buffer
      case result of
        Left _ -> return Nothing
        Right a -> return (Just a)


slicer :: Int -> Int -> (P.Pos -> P.Pos -> IO a) -> P.Parser () a
slicer start end act =
  P.Parser $ \_ (P.State pos last indent cursor modes) ->
    do  a <- act (P.plus pos start) (P.plus pos end)
        P.cok a (P.State last last indent cursor modes)


stringLines :: [String]
stringLines =
  [ "empty " ++ Show.string S.empty ++ Show.bool (S.isEmpty S.empty)
  , "ascii " ++ Show.string [S.ascii|Ascii literal 'x' \ y|]
  , "size " ++ Show.list (show . S.size) strings
  , "isEmpty " ++ concatMap (Show.bool . S.isEmpty) strings
  , "toBuilder " ++ Show.list Show.string strings
  , "toEscapedBuilder " ++ Show.list (Show.builder . S.toEscapedBuilder 0x2E 0x24) strings
  , "toChars " ++ Show.list (Show.chars . S.toChars) strings
  , "contains " ++ concatMap (\s -> concatMap (\w -> Show.bool (S.contains w s)) [0x2E, 0x61, 0x39, 0xC3, 0xE2, 0xFF]) strings
  , "startsWith " ++ concatMap (\x -> concatMap (\y -> Show.bool (S.startsWith x y)) strings) strings
  , "dropBytes " ++ Show.list (\s -> Show.string (S.dropBytes 0 s) ++ Show.string (S.dropBytes (S.size s) s)) strings
  , "dropBytes " ++ Show.list (\n -> Show.string (S.dropBytes n [S.ascii|Elm.Kernel.List|])) [0, 1, 4, 11, 14, 15]
  , "equal " ++ concatMap (\x -> concatMap (\y -> Show.bool (S.equal x y)) strings) strings
  , "==" ++ concatMap (\x -> concatMap (\y -> Show.bool (x == y)) strings) strings
  , "compareFast " ++ concatMap (\x -> concatMap (\y -> Show.order (S.compareFast x y)) strings) strings
  , "compareLexical " ++ concatMap (\x -> concatMap (\y -> Show.order (S.compareLexical x y)) strings) strings
  , "compare " ++ concatMap (\x -> concatMap (\y -> Show.order (compare x y)) strings) strings
  , "sort " ++ Show.list Show.string (List.sort strings)
  , "map " ++ Show.list Show.string (Map.keys (Map.fromList (map (\s -> (s, S.size s)) strings)))
  , "join " ++ Show.list (\s -> Show.string (S.join s 0x24 s)) strings
  , "split " ++ Show.list (\s -> Show.list Show.string (S.split 0x2E s)) (filter (\s -> S.size s < 1000) strings)
  , "split " ++ Show.list (\s -> show (length (S.split 0x2E s)) ++ Show.string (S.join S.empty 0x2E (last (S.split 0x2E s)))) strings
  , "prepend3 " ++ Show.list (Show.string . S.prepend3 0x61 0x5F 0x7A) strings
  , "fromBytes " ++ Show.string (S.fromBytes []) ++ Show.string (S.fromBytes [0x61, 0xC3, 0xA9])
  , "varIndexed " ++ Show.list (Show.string . S.varIndexed) Show.numbers
  , "varIndexed " ++ show (List.foldl' (\sum n -> sum + S.size (S.varIndexed n)) 0 [0 .. 20000])
  , "letterName " ++ Show.list (Show.string . S.letterName) Show.numbers
  , "indexed " ++ Show.list (\s -> Show.list (Show.string . S.indexed s) Show.numbers) (filter (not . S.isEmpty) strings)
  ]


utf8Lines :: [String]
utf8Lines =
  [ "empty " ++ utf8 Utf8.empty ++ Show.bool (Utf8.isEmpty Utf8.empty)
  , "size " ++ Show.list (show . Utf8.size) utf8s
  , "isEmpty " ++ concatMap (Show.bool . Utf8.isEmpty) utf8s
  , "toBuilder " ++ Show.list utf8 utf8s
  , "toEscapedBuilder " ++ Show.list (Show.builder . Utf8.toEscapedBuilder 0x2E 0x5F) utf8s
  , "toChars " ++ Show.list (Show.chars . Utf8.toChars) utf8s
  , "contains " ++ concatMap (\s -> concatMap (\w -> Show.bool (Utf8.contains w s)) [0x2E, 0x61, 0x39, 0xC3, 0xE2, 0xFF]) utf8s
  , "startsWith " ++ concatMap (\x -> concatMap (\y -> Show.bool (Utf8.startsWith x y)) utf8s) utf8s
  , "startsWithChar " ++ concatMap (Show.bool . Utf8.startsWithChar (\c -> c >= 'a')) utf8s
  , "endsWithWord8 " ++ concatMap (\s -> concatMap (\w -> Show.bool (Utf8.endsWithWord8 w s)) [0x2E, 0x61, 0x39]) utf8s
  , "split " ++ Show.list (\s -> Show.list utf8 (Utf8.split 0x2E s)) (filter (\s -> Utf8.size s < 1000) utf8s)
  , "split " ++ Show.list (\s -> show (length (Utf8.split 0x2E s))) utf8s
  , "join " ++ utf8 (Utf8.join 0x2F utf8s) ++ utf8 (Utf8.join 0x2F ([] :: [Utf8.Utf8 ()])) ++ utf8 (Utf8.join 0x2F (take 2 utf8s))
  , "==" ++ concatMap (\x -> concatMap (\y -> Show.bool (x == y)) utf8s) utf8s
  , "compare " ++ concatMap (\x -> concatMap (\y -> Show.order (compare x y)) utf8s) utf8s
  , "sort " ++ Show.list utf8 (List.sort utf8s)
  , "map " ++ Show.list utf8 (Map.keys (Map.fromList (map (\s -> (s, Utf8.size s)) utf8s)))
  , "toString " ++ Show.list (Show.string . Utf8.toString) utf8s
  , "fromString " ++ Show.list (utf8 . Utf8.fromString) strings
  , "encode " ++ Show.list (Show.builder . Utf8.encode8) (filter (\s -> Utf8.size s < 256) utf8s)
  , "encode " ++ Show.list (Show.builder . Utf8.encode16) utf8s
  , "encode " ++ Show.list (Show.builder . Utf8.encode32) utf8s
  ]


utf8 :: Utf8.Utf8 () -> String
utf8 s =
  Show.builder (Utf8.toBuilder s)


nameLines :: [String]
nameLines =
  [ "N " ++ Show.list (Show.string . N.toString) (Map.keys (Map.fromList (map (\s -> (N.fromString s, ())) strings)))
  , "N " ++ Show.list (Show.builder . N.encode) (filter (\n -> N.size n < 256) (map N.fromString strings))
  , "N " ++ Show.list (Show.builder . N.toBuilder) [ N.true, N.false, N.a, N.b, N.c, N.first, N.second, N.unit, N.pair, N.triple, N.update, N.cons, N.nil, N.fromArray, N.identity, N.negate, N.todo, N.main, N.replValueToPrint, [N.ascii|lit|] ]
  , "N " ++ Show.list (Show.chars . N.toChars) (map N.fromString strings)
  , "N " ++ Show.bool (N.a == N.b) ++ Show.bool (N.a /= N.b) ++ Show.bool (N.main == N.fromString (S.fromChars "main")) ++ Show.bool (N.main `elem` [N.a, N.main])
  , "Op " ++ Show.list (Show.string . Op.toString) (Set.toList (Set.fromList [ Op.add, Op.sub, Op.mul, Op.div, Op.eq, Op.ne, Op.lt, Op.gt, Op.le, Op.ge, Op.and, Op.or, Op.app, Op.apL, Op.apR, Op.cons ]))
  , "Op " ++ Show.order (compare (Op.Precedence 3) (Op.Precedence 9)) ++ Show.order (compare Op.apL Op.lt)
  , "T " ++ Show.list (Show.string . T.nameToString) (List.sort [ T.bool, T.char, T.int, T.float, T.string, T.maybe, T.result, T.list, T.array, T.never, T.program, T.cmd, T.sub, T.task, T.router, T.vec2, T.vec3, T.vec4, T.mat4, T.texture, T.shader, T.value, T.node ])
  , "T " ++ Show.list (Show.string . N.toString . T.nameToName . T.nameFromString) strings
  , "Module " ++ Show.list (Show.string . Module.toString) (Map.keys (Map.fromList (map (\s -> (Module.fromString s, ())) strings)))
  , "Module " ++ Show.list (Show.string . Module.toString . Module.fromLexical) (Map.keys (Map.fromList (map (\s -> (Module.toLexical (Module.fromString s), ())) strings)))
  , "Module " ++ Show.list (Show.chars . Module.toFilePath) modules
  , "Module " ++ Show.list (Show.chars . Module.toDashPath) modules
  , "Module " ++ Show.list (Show.string . Module.prefixToString . Module.toPrefix) modules
  , "Module " ++ Show.list (Show.bool . Module.isKernel) modules
  , "Module " ++ Show.list (Show.string . Module.kernelToString . Module.getKernel) (filter Module.isKernel modules)
  , "Module " ++ Show.list (Show.string . Module.toString) (List.sort [ Module.main, Module.repl, Module.basics, Module.bitwise, Module.debug, Module.list, Module.array, Module.dict, Module.maybe, Module.result, Module.string, Module.char, Module.tuple, Module.platform, Module.platform_cmd, Module.platform_sub, Module.jsArray, Module.virtualDom, Module.json_decode, Module.json_encode, Module.webgl, Module.webgl_texture, Module.math_vector2, Module.math_vector3, Module.math_vector4, Module.math_matrix4 ])
  , "Var " ++ Show.list var (map Var.varFromString strings)
  , "Var " ++ Show.list var (Set.toList (Set.fromList (map Var.varFromString strings ++ [ Var.a, Var.b, Var.c ])))
  , "Var " ++ Show.list var (concatMap (\n -> [ Var.genAny n, Var.genComparable n, Var.genAppendable n, Var.genCompAppend n, Var.genNumber n ]) Show.numbers)
  , "Var " ++ concatMap (\x -> concatMap (\y -> Var.unifyFlexWithFlex x y "=" "l" "r" "c" "!" ++ Var.unifyRigidWithFlex x y "o" "e") constraints) constraints
  , "Var " ++ Show.list (Show.builder . Var.eVar . Var.varFromString) (filter (\s -> S.size s < 256) strings)
  ]


modules :: [Module.Name]
modules =
  map Module.fromString strings


constraints :: [Var.Constraint]
constraints =
  [ Var.Any, Var.Comparable, Var.Appendable, Var.CompAppend, Var.Number ]


var :: Var.Var -> String
var (Var.Var name constraint) =
  Show.string name ++
  case constraint of
    Var.Any -> "any"
    Var.Comparable -> "comparable"
    Var.Appendable -> "appendable"
    Var.CompAppend -> "compappend"
    Var.Number -> "number"


ioLines :: IO [String]
ioLines =
  do  pieces <- mapM (\(start, end) -> within buffer start end S.fromAddr) ranges
      names <- mapM (\(start, end) -> within buffer start end N.fromAddr) ranges
      utfs <- mapM (\(start, end) -> within buffer start end Utf8.fromAddr) ranges
      vars <- mapM (\s -> within (Show.raw s) 0 (BS.length (Show.raw s)) Var.varFromAddr) Show.texts
      strict <- mapM S.toByteString strings
      decoded <- mapM (\s -> D.fromByteString N.decode (Show.built (N.encode (N.fromString s)))) (filter (\s -> S.size s < 256) strings)
      chompers <- mapM chomp Show.raws
      return
        [ "fromAddr " ++ Show.list (maybe "-" Show.string) pieces
        , "fromAddr " ++ Show.list (maybe "-" (Show.string . N.toString)) names
        , "fromAddr " ++ Show.list (maybe "-" utf8) utfs
        , "fromAddr " ++ Show.list (maybe "-" var) vars
        , "toByteString " ++ Show.list Show.bytes strict
        , "decode " ++ Show.list (either id (Show.string . N.toString)) decoded
        , "chomper " ++ Show.list id chompers
        ]


chomp :: BS.ByteString -> IO String
chomp raw =
  do  result <- within raw 0 (BS.length raw) $ \start end ->
        Module.chomper start end
          (\pos problem -> return (show (P.minus pos start) ++ bad problem))
          (\pos name -> return (show (P.minus pos start) ++ Show.string (Module.toString name)))
      return (maybe "-" id result)


bad :: Module.Problem -> String
bad problem =
  case problem of
    Module.NeedUpperAtStart -> "start"
    Module.NeedUpperAfterDot -> "dot"
    Module.Over256 -> "256"
    Module.Stuck -> "stuck"


buffer :: BS.ByteString
buffer =
  Show.raw "module Main exposing (x, \233\8364\128512)"


ranges :: [(Int, Int)]
ranges =
  [ (0, 0), (0, 6), (7, 11), (12, 20), (0, 25), (25, 27), (27, 30), (30, 34), (25, 35) ]
