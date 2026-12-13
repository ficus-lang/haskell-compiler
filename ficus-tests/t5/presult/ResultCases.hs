{-# OPTIONS_GHC -fno-full-laziness -fno-cse #-}
module ResultCases where

-- The pilot P-result (T5-rules5): Reporting.Result, Canonicalize.Pattern and Canonicalize.Type on the patterns and types of real
-- modules. Written once, in Haskell; t5 translates it with the compiler's modules. Every module of the list is read and parsed, its
-- environment is made as in Canonicalize.Module from the interfaces of its imports, and then every pattern and every type annotation
-- in it is canonicalized: as it is, and changed in the ways that give each error of the two modules.
--
-- T5_RESULT is "list rounds": the list of the modules, and 0 to print every result and every report, or how often to do the work and
-- print only counts (for the time, "g" before the number: only what is as it was, without the errors; with full laziness GHC would do the repeated work once).

import qualified Data.ByteString as BS
import qualified Data.Char as Char
import qualified Data.List as List
import qualified Data.Map.Strict as Map
import qualified System.Environment as Env

import qualified AST.Canonical as Can
import qualified AST.Prim.Module as Module
import qualified AST.Prim.Name as N
import qualified AST.Prim.TypeName as T
import qualified AST.Prim.TypeVar as TV
import qualified AST.Source as Src
import qualified Bytes.Cursor as Cursor
import qualified Bytes.Decode as D
import qualified Canonicalize.Environment as Environment
import qualified Canonicalize.Environment.Foreign as Foreign
import qualified Canonicalize.Environment.Local as Local
import qualified Canonicalize.Pattern as Pattern
import qualified Canonicalize.Type as Type
import qualified Data.Index as Index
import qualified Data.OneOrMore as OneOrMore
import qualified Elm.Interface as I
import qualified Elm.ModuleName as ModuleName
import qualified Elm.Package as Pkg
import qualified Elm.String as ES
import qualified Ficus.Flags as Flags
import qualified File
import qualified Parse.Module as Parse
import qualified Reporting.Annotation as A
import qualified Reporting.Doc as Doc
import qualified Reporting.Error.Canonicalize as Error
import qualified Reporting.Render.Code as Code
import qualified Reporting.Report as Report
import qualified Reporting.Result as Result
import qualified String as S


type Ifaces = Map.Map Module.Name I.Interface


run :: IO ()
run =
  do  Flags.setKeepModules True           -- as Make.run for C: the checks of `.fic`
      setting <- Env.lookupEnv "T5_RESULT"
      case fmap words setting of
        Just [list, rounds] ->
          do  text <- readFile list
              jobs rounds (lines text) Map.empty (0, 0)
        _ ->
          putStrLn "T5_RESULT is not set"


-- a line of the list: "i FILE", the interfaces for the modules that follow, or "m FILE"
jobs :: String -> [String] -> Ifaces -> (Int, Int) -> IO ()
jobs rounds list ifaces (good, bad) =
  case list of
    [] ->
      putStrLn ("all: " ++ show good ++ " good, " ++ show bad ++ " errors")

    line : rest ->
      case words line of
        ["i", path] ->
          do  found <- File.readBytes (D.dict32 Module.dName I.dInterface) path
              case found of
                Just new -> jobs rounds rest new (good, bad)
                Nothing -> putStrLn ("no interfaces in " ++ path)

        ["m", path] ->
          do  source <- File.readUtf8 path
              parsed <- Parse.fromByteString Parse.Application source
              case parsed of
                Left _ ->
                  do  say rounds ("module " ++ path ++ ": not parsed")
                      jobs rounds rest ifaces (good, bad)

                Right modul ->
                  if all (known ifaces) (Src._imports modul)
                  then
                    do  (g, b) <- oneModule rounds path source ifaces modul
                        jobs rounds rest ifaces (good + g, bad + b)
                  else
                    do  say rounds ("module " ++ path ++ ": an import has no interface")
                        jobs rounds rest ifaces (good, bad)

        _ ->
          jobs rounds rest ifaces (good, bad)


say :: String -> String -> IO ()
say rounds line =
  if rounds == "0" then putStrLn line else return ()


known :: Ifaces -> Src.Import -> Bool
known ifaces (Src.Import (A.At _ name) _ _) =
  Map.member name ifaces


oneModule :: String -> FilePath -> BS.ByteString -> Ifaces -> Src.Module -> IO (Int, Int)
oneModule rounds path source ifaces modul =
  let
    home = ModuleName.Canonical Pkg.dummyName (Src.getName modul)
    environment = fmap (\(env, _, _) -> env) (Foreign.createInitialEnv False home ifaces (Src._imports modul) >>= Local.add modul)
    code = Code.toSource source
  in
  case result environment of
    Left errors ->
      do  say rounds ("module " ++ path ++ ": no environment")
          mapM_ (say rounds) (map (report code) errors)
          return (0, length errors)

    Right env ->
      let
        record = recordOf modul
        patterns = concatMap valuePatterns (map A.toValue (Src._values modul))
        ways all_ = if List.isPrefixOf "g" rounds then [0] else all_
        types = concatMap valueTypes (map A.toValue (Src._values modul)) ++ declaredTypes modul
      in
      if rounds == "0" then
        do  putStrLn ("module " ++ path ++ ": " ++ show (length patterns) ++ " patterns, " ++ show (length types) ++ " types")
            p <- mapM (printed code showBound) [ ("p" ++ show k, bound env record k p) | k <- patternWays, p <- patterns ]
            t <- mapM (printed code showAnnotation) [ ("t" ++ show k, Type.toAnnotation env (changedType k t)) | k <- typeWays, t <- types ]
            return (total (p ++ t))
      else
        return (total (repeated (count (dropWhile (== 'g') rounds))
          ([ counted boundSize (bound env record k p) | k <- ways patternWays, p <- patterns ] ++ [ counted annotationSize (Type.toAnnotation env (changedType k t)) | k <- ways typeWays, t <- types ])
          (\_ -> [ counted boundSize (bound env record k p) | k <- ways patternWays, p <- patterns ] ++ [ counted annotationSize (Type.toAnnotation env (changedType k t)) | k <- ways typeWays, t <- types ])))


count :: String -> Int
count =
  List.foldl' (\n c -> 10 * n + Char.ord c - 48) 0


-- the work of the first round, and done again for each other round
repeated :: Int -> [(Int, Int)] -> (Int -> [(Int, Int)]) -> [(Int, Int)]
repeated rounds first again =
  if rounds <= 1 then first else repeated (rounds - 1) (total (again rounds) : [total first]) again


total :: [(Int, Int)] -> (Int, Int)
total =
  List.foldl' (\(a, b) (c, d) -> let { x = a + c; y = b + d } in x `seq` y `seq` (x, y)) (0, 0)


result :: Result.Result () [w] e a -> Either [e] a
result r =
  case Result.run r of
    (_, Left errors) -> Left (OneOrMore.destruct (:) errors)
    (_, Right a) -> Right a


printed :: Code.Source -> (a -> String) -> (String, Result.Result () [w] Error.Error a) -> IO (Int, Int)
printed code shown (name, r) =
  case result r of
    Right a ->
      do  putStrLn (name ++ " " ++ shown a)
          return (1, 0)

    Left errors ->
      do  putStrLn (name ++ " " ++ show (length errors) ++ " errors")
          mapM_ putStrLn (map (report code) errors)
          return (0, length errors)


counted :: (a -> Int) -> Result.Result () [w] e a -> (Int, Int)
counted size r =
  case result r of
    Right a -> (size a, 0)
    Left errors -> (0, length errors)


report :: Code.Source -> Error.Error -> String
report code err =
  case Error.toReport code err of
    Report.Report title region _ message -> "  " ++ title ++ " " ++ showRegion region ++ "\n" ++ Doc.toString message



-- THE PATTERNS AND TYPES OF A MODULE


type Found = (Error.DuplicatePatternContext, [Src.Pattern])


valuePatterns :: Src.Value -> [Found]
valuePatterns (Src.Value (A.At _ name) args body _) =
  (Error.DPFuncArgs name, args) : patternsIn body


patternsIn :: Src.Expr -> [Found]
patternsIn expr@(A.At _ e) =
  let below = concatMap patternsIn (parts expr) in
  case e of
    Src.Lambda args _ -> (Error.DPLambdaArgs, args) : below
    Src.Case _ branches -> map (\(p, _) -> (Error.DPCaseBranch, [p])) branches ++ below
    Src.Let defs _ -> concatMap (defPatterns . A.toValue) defs ++ below
    _ -> below


defPatterns :: Src.Def -> [Found]
defPatterns def =
  case def of
    Src.Define (A.At _ name) args _ _ -> [(Error.DPFuncArgs name, args)]
    Src.Destruct p _ -> [(Error.DPDestruct, [p])]


parts :: Src.Expr -> [Src.Expr]
parts (A.At _ expr) =
  case expr of
    Src.List es -> es
    Src.Negate e -> [e]
    Src.Binops pairs e -> map fst pairs ++ [e]
    Src.Lambda _ e -> [e]
    Src.Call f es -> f : es
    Src.If branches e -> concatMap (\(a, b) -> [a, b]) branches ++ [e]
    Src.Let defs e -> map (defBody . A.toValue) defs ++ [e]
    Src.Case e branches -> e : map snd branches
    Src.Access e _ -> [e]
    Src.Update _ fields -> map snd fields
    Src.Record fields -> map snd fields
    Src.Tuple a b cs -> a : b : cs
    _ -> []


defBody :: Src.Def -> Src.Expr
defBody def =
  case def of
    Src.Define _ _ body _ -> body
    Src.Destruct _ body -> body


valueTypes :: Src.Value -> [Src.Type]
valueTypes (Src.Value _ _ body tipe) =
  maybe [] (: []) tipe ++ typesIn body


typesIn :: Src.Expr -> [Src.Type]
typesIn expr@(A.At _ e) =
  (case e of
    Src.Let defs _ -> concatMap (defTypes . A.toValue) defs
    _ -> []) ++ concatMap typesIn (parts expr)


defTypes :: Src.Def -> [Src.Type]
defTypes def =
  case def of
    Src.Define _ _ _ (Just tipe) -> [tipe]
    _ -> []


declaredTypes :: Src.Module -> [Src.Type]
declaredTypes modul =
  concatMap (\(A.At _ (Src.Union _ _ ctors)) -> concatMap snd ctors) (Src._unions modul)
  ++ map (\(A.At _ (Src.Alias _ _ tipe)) -> tipe) (Src._aliases modul)



-- CHANGES


patternWays, typeWays :: [Int]
patternWays = [0, 1, 2, 3, 4, 5, 6]
typeWays = [0, 1, 2, 3, 4, 5, 6]


bound :: Environment.Env -> N.Name -> Int -> Found -> Result.Result i w Error.Error ([Can.Pattern], Pattern.Bindings)
bound env record way (context, patterns) =
  Pattern.verify context (traverse (Pattern.canonicalize env) (map (changedPattern record way) patterns))


-- the first record alias of the module: its constructor cannot stand in a pattern
recordOf :: Src.Module -> N.Name
recordOf modul =
  case concatMap recordAlias (Src._aliases modul) of
    name : _ -> name
    [] -> N.fromString (S.fromChars "NoRecord")


recordAlias :: A.Located Src.Alias -> [N.Name]
recordAlias (A.At _ (Src.Alias (A.At _ name) _ (A.At _ tipe))) =
  case tipe of
    Src.TRecord _ Nothing -> [N.fromString (S.fromChars (T.nameToChars name))]
    _ -> []


-- 1: an argument less, or a tuple of five; 2: every variable has one name; 3: no constructor is known; 4: the arguments turned round;
-- 5: an argument more, and numbers that need more than 64 bits; 6: a record constructor
changedPattern :: N.Name -> Int -> Src.Pattern -> Src.Pattern
changedPattern record way (A.At region pattern) =
  let
    inner = changedPattern record way
    args = changedArgs way . map inner
  in
  A.At region $
  case pattern of
    Src.PVar name -> Src.PVar (variable way name)
    Src.PRecord fields -> Src.PRecord (map (fmap (variable way)) fields)
    Src.PAlias p name -> Src.PAlias (inner p) (fmap (variable way) name)
    Src.PTuple a b cs -> Src.PTuple (inner a) (inner b) (map inner cs ++ (if way == 1 then [a, b, a] else []))
    Src.PCtor r name ps -> Src.PCtor r (if way == 3 then renamed name else if way == 6 then record else name) (args ps ++ (if way == 5 then [A.At r Src.PAnything] else []))
    Src.PInt n -> Src.PInt (if way == 5 then n + 9223372036854775807 else n)
    Src.PCtorQual r home name ps -> Src.PCtorQual r home (if way == 3 then renamed name else name) (args ps)
    Src.PList ps -> Src.PList (map inner ps)
    Src.PCons a b -> Src.PCons (inner a) (inner b)
    _ -> pattern


changedArgs :: Int -> [a] -> [a]
changedArgs way args =
  case way of
    1 -> drop 1 args
    4 -> reverse args
    _ -> args


variable :: Int -> N.Name -> N.Name
variable way name =
  if way == 2 then N.fromString (S.fromChars "same") else name


renamed :: N.Name -> N.Name
renamed name =
  N.fromString (S.fromChars (N.toChars name ++ "s"))


-- 1: an argument less, or a tuple of five; 2: every variable has one name, also the one of a record; 3: no type is known; 4: every
-- field has one name; 5: an argument more; 6: every argument is ()
changedType :: Int -> Src.Type -> Src.Type
changedType way (A.At region tipe) =
  let
    inner = changedType way
    args ts = if way == 6 then map (\(A.At r _) -> A.At r Src.TUnit) ts else changedArgs way (map inner ts)
    name_ n = if way == 3 then T.nameFromString (S.fromChars (T.nameToChars n ++ "s")) else n
    field n = if way == 4 then N.fromString (S.fromChars "same") else n
  in
  A.At region $
  case tipe of
    Src.TLambda a b -> Src.TLambda (inner a) (inner b)
    Src.TVar x -> Src.TVar (typeVariable way x)
    Src.TType r name ts -> Src.TType r (name_ name) (args ts ++ (if way == 5 then [A.At r Src.TUnit] else []))
    Src.TTypeQual r home name ts -> Src.TTypeQual r home (name_ name) (args ts)
    Src.TRecord fields ext -> Src.TRecord (map (\(n, t) -> (fmap field n, inner t)) fields) (fmap (fmap (typeVariable way)) ext)
    Src.TUnit -> Src.TUnit
    Src.TTuple a b cs -> Src.TTuple (inner a) (inner b) (map inner cs ++ (if way == 1 then [a, b, a] else []))


typeVariable :: Int -> TV.Var -> TV.Var
typeVariable way x =
  if way == 2 then TV.varFromString (S.fromChars "same") else x



-- SHOWING


showCursor :: Cursor.Cursor -> String
showCursor c =
  let (row, col) = A.toEditorRowCol c in show row ++ ":" ++ show col


showRegion :: A.Region -> String
showRegion (A.Region a b) =
  showCursor a ++ "-" ++ showCursor b


showHome :: ModuleName.Canonical -> String
showHome (ModuleName.Canonical pkg name) =
  Pkg.toChars pkg ++ ":" ++ Module.toChars name


showList' :: (a -> String) -> [a] -> String
showList' shown xs =
  "[" ++ List.intercalate "," (map shown xs) ++ "]"


showBound :: ([Can.Pattern], Pattern.Bindings) -> String
showBound (patterns, bindings) =
  showList' showPattern patterns ++ " " ++ showList' (\(n, r) -> N.toChars n ++ "@" ++ showRegion r) (Map.toList bindings)


showPattern :: Can.Pattern -> String
showPattern (A.At region pattern) =
  showRegion region ++ " " ++
  case pattern of
    Can.PAnything -> "_"
    Can.PVar name -> N.toChars name
    Can.PRecord names -> "{" ++ List.intercalate "," (map N.toChars names) ++ "}"
    Can.PAlias p name -> "(" ++ showPattern p ++ " as " ++ N.toChars name ++ ")"
    Can.PUnit -> "()"
    Can.PPair a b -> "(" ++ showPattern a ++ "," ++ showPattern b ++ ")"
    Can.PTriple a b c -> "(" ++ showPattern a ++ "," ++ showPattern b ++ "," ++ showPattern c ++ ")"
    Can.PList ps -> showList' showPattern ps
    Can.PCons a b -> "(" ++ showPattern a ++ " :: " ++ showPattern b ++ ")"
    Can.PBool union b -> showUnion union ++ show b
    Can.PChr c -> "'" ++ show (Char.ord c)
    Can.PStr s -> "\"" ++ ES.toChars s ++ "\""
    Can.PInt n -> show n
    Can.PCtor home tipe union name index args ->
      "(" ++ showHome home ++ "." ++ T.nameToChars tipe ++ showUnion union ++ N.toChars name ++ "#" ++ show (Index.toMachine index) ++ concatMap showArg args ++ ")"


showArg :: Can.PatternCtorArg -> String
showArg (Can.PatternCtorArg index tipe pattern) =
  " " ++ show (Index.toMachine index) ++ ":" ++ showType tipe ++ "=" ++ showPattern pattern


showUnion :: Can.Union -> String
showUnion (Can.Union vars alts n _) =
  "<" ++ List.intercalate "," (map TV.varToChars vars) ++ "|" ++ List.intercalate "," (map (\(Can.Ctor name _ _ _) -> N.toChars name) alts) ++ "|" ++ show n ++ ">"


showAnnotation :: Can.Annotation -> String
showAnnotation (Can.Forall free tipe) =
  "forall " ++ unwords (map TV.varToChars (Map.keys free)) ++ ". " ++ showType tipe


showType :: Can.Type -> String
showType tipe =
  case tipe of
    Can.TLambda a b -> "(" ++ showType a ++ " -> " ++ showType b ++ ")"
    Can.TVar x -> TV.varToChars x
    Can.TType home name args -> "(" ++ showHome home ++ "." ++ T.nameToChars name ++ concatMap ((' ' :) . showType) args ++ ")"
    Can.TRecord fields ext ->
      "{" ++ maybe "" TV.varToChars ext ++ "|" ++ List.intercalate "," (map (\(n, Can.FieldType index t) -> N.toChars n ++ "#" ++ show index ++ ":" ++ showType t) (Map.toList fields)) ++ "}"
    Can.TUnit -> "()"
    Can.TPair a b -> "(" ++ showType a ++ "," ++ showType b ++ ")"
    Can.TTriple a b c -> "(" ++ showType a ++ "," ++ showType b ++ "," ++ showType c ++ ")"
    Can.TAlias home name args aliased ->
      "(alias " ++ showHome home ++ "." ++ T.nameToChars name ++ concatMap (\(x, t) -> " " ++ TV.varToChars x ++ "=" ++ showType t) args ++ " " ++
      (case aliased of { Can.Holey t -> "holey " ++ showType t; Can.Filled t -> "filled " ++ showType t }) ++ ")"



-- COUNTING: every constructor of a result, so that all of it is computed


boundSize :: ([Can.Pattern], Pattern.Bindings) -> Int
boundSize (patterns, bindings) =
  List.foldl' (\n p -> n + patternSize p) (Map.size bindings) patterns


patternSize :: Can.Pattern -> Int
patternSize (A.At _ pattern) =
  case pattern of
    Can.PAlias p _ -> 1 + patternSize p
    Can.PPair a b -> 1 + patternSize a + patternSize b
    Can.PTriple a b c -> 1 + patternSize a + patternSize b + patternSize c
    Can.PList ps -> List.foldl' (\n p -> n + patternSize p) 1 ps
    Can.PCons a b -> 1 + patternSize a + patternSize b
    Can.PCtor _ _ _ _ _ args -> List.foldl' (\n (Can.PatternCtorArg _ _ p) -> n + patternSize p) 1 args
    _ -> 1


annotationSize :: Can.Annotation -> Int
annotationSize (Can.Forall free tipe) =
  Map.size free + typeSize tipe


typeSize :: Can.Type -> Int
typeSize tipe =
  case tipe of
    Can.TLambda a b -> 1 + typeSize a + typeSize b
    Can.TType _ _ args -> List.foldl' (\n t -> n + typeSize t) 1 args
    Can.TRecord fields _ -> Map.foldl (\n (Can.FieldType _ t) -> n + typeSize t) 1 fields
    Can.TPair a b -> 1 + typeSize a + typeSize b
    Can.TTriple a b c -> 1 + typeSize a + typeSize b + typeSize c
    Can.TAlias _ _ args _ -> List.foldl' (\n (_, t) -> n + typeSize t) 1 args
    _ -> 1
