module Lsp.Walk
  ( spots
  , definitions
  , unannotated
  )
  where

-- L2: the spots of a module: every local and top-level name with its type and where it is defined, from the canonical AST (the
-- scope walk) and the types of Type.Readout. Pure.

import qualified Data.Char as Char
import qualified Data.List as List
import qualified Data.Map as Map

import qualified AST.Canonical as Can
import qualified AST.Prim.Module as Module
import qualified AST.Prim.Name as N
import qualified AST.Prim.TypeName as T
import qualified AST.Prim.TypeVar as T
import qualified AST.Source as Src
import qualified Elm.ModuleName as ModuleName
import qualified Lsp.Index as Index
import Lsp.Index (Range(..), Spot(..), Target(..))
import qualified Reporting.Annotation as A
import qualified Reporting.Doc as D
import qualified Reporting.Render.Type as RT
import qualified Reporting.Render.Type.Localizer as Localizer
import qualified String as S
import qualified Type.Readout as Readout
import qualified Type.Recorder as Recorder
import Type.Recorder.Key (DefKey)


type Locals =
  Map.Map [Char] (Range, Maybe [Char])      -- the binder and its printed type


data Env =
  Env
    { _home :: ModuleName.Canonical
    , _localizer :: Localizer.Localizer
    , _annotations :: Map.Map N.Name Can.Annotation
    , _typed :: Readout.Typed
    , _lines :: [[Char]]
    , _tops :: Map.Map [Char] Range        -- the name regions of the top-level definitions
    }


spots
  :: Localizer.Localizer
  -> Can.Module
  -> Map.Map N.Name Can.Annotation
  -> Readout.Typed
  -> [Char]
  -> [Spot ModuleName.Canonical]
spots localizer (Can.Module home _ _ decls _ _ _ _) annotations typed source =
  let
    defs = declList decls
    tops = Map.fromList [ (N.toChars name, Index.rangeOf region) | def <- defs, let A.At region name = defName def ]
    env = Env home localizer annotations typed (List.lines source) tops
  in
  concatMap (topDef env) defs


-- | L2b: the top-level definitions without a type annotation: the name, its region and the annotation that would say its inferred
-- type. Nothing for a type that the module could not write (a type of a module that it does not import).
unannotated
  :: Localizer.Localizer
  -> Can.Module
  -> [Module.Name]                        -- the imports
  -> Map.Map N.Name Can.Annotation
  -> [Char]
  -> [([Char], Range, Maybe [Char])]
unannotated localizer (Can.Module home _ _ decls _ _ _ _) imports annotations source =
  let
    env = Env home localizer annotations (Readout.Typed Map.empty Map.empty) (List.lines source) Map.empty
    one def =
      case def of
        Can.TypedDef _ _ _ _ _ -> []
        Can.Def (A.At region name) _ _ ->
          case shown (N.toChars name) of
            Nothing -> []
            Just label ->
              let
                member = reverse (takeWhile (/= '.') (reverse label))
                range = Index.rangeOf region
                annotation =
                  case Map.lookup name annotations of
                    Just (Can.Forall _ tipe) | writable home imports tipe ->
                      let text = signature env member tipe in
                      if any (`elem` "?#$") text then Nothing else Just text
                    _ -> Nothing
              in
              -- a derived member has no name of its own in the source
              if slice (_lines env) range == member then [ (member, range, annotation) ] else []
  in
  concatMap one (declList decls)


slice :: [[Char]] -> Range -> [Char]
slice sourceLines (Range sr sc er ec) =
  case drop (sr - 1) sourceLines of
    line : _ | sr == er -> take (ec - sc) (drop (sc - 1) line)
    _ -> ""


writable :: ModuleName.Canonical -> [Module.Name] -> Can.Type -> Bool
writable home imports tipe =
  let
    go = writable home imports
    known (ModuleName.Canonical pkg name) =
      ModuleName.Canonical pkg name == home || name `elem` imports
  in
  case tipe of
    Can.TLambda a b -> go a && go b
    Can.TVar _ -> True
    Can.TType from _ args -> known from && all go args
    Can.TRecord fields _ -> all (\(Can.FieldType _ t) -> go t) (Map.elems fields)
    Can.TUnit -> True
    Can.TPair a b -> go a && go b
    Can.TTriple a b c -> go a && go b && go c
    Can.TAlias from _ args _ -> known from && all (go . snd) args


declList :: Can.Decls -> [Can.Def]
declList decls =
  case decls of
    Can.Declare def rest -> def : declList rest
    Can.DeclareRec def defs rest -> def : defs ++ declList rest
    Can.SaveTheEnvironment -> []


defName :: Can.Def -> A.Located N.Name
defName def =
  case def of
    Can.Def name _ _ -> name
    Can.TypedDef name _ _ _ _ -> name


-- | `Type$$member` of a `where` block is `Type.member`; names with a `$` of the compiler are not shown
shown :: [Char] -> Maybe [Char]
shown name =
  case List.break (== '$') name of
    (tipe@(_ : _), '$' : '$' : member@(c : _)) | c /= '$' -> Just (tipe ++ "." ++ member)
    (_, []) -> Just name
    _ -> Nothing


spot :: Range -> [Char] -> Maybe [Char] -> Target ModuleName.Canonical -> [Spot ModuleName.Canonical]
spot range name tipe target =
  case shown name of
    Just label -> [ Spot range label tipe target ]
    Nothing -> []


topDef :: Env -> Can.Def -> [Spot ModuleName.Canonical]
topDef env def =
  let
    A.At region name = defName def
    range = Index.rangeOf region
    tipe = fmap (annotationText env (N.toChars name)) (Map.lookup name (_annotations env))
  in
  spot range (N.toChars name) tipe (There (_home env) (N.toChars name)) ++ defBody env Map.empty def


-- | the arguments and the body of a definition
defBody :: Env -> Locals -> Can.Def -> [Spot ModuleName.Canonical]
defBody env locals def =
  case def of
    Can.Def _ args body -> patternsThen env locals args body
    Can.TypedDef _ _ typedArgs body _ -> patternsThen env locals (map fst typedArgs) body


patternsThen :: Env -> Locals -> [Can.Pattern] -> Can.Expr -> [Spot ModuleName.Canonical]
patternsThen env locals patterns body =
  let (found, bound) = bindAll env patterns in
  found ++ expr env (Map.union bound locals) body


bindAll :: Env -> [Can.Pattern] -> ([Spot ModuleName.Canonical], Locals)
bindAll env patterns =
  let results = map (pattern env) patterns in
  (concatMap fst results, Map.unions (map snd results))


-- | the spots of a pattern and the names it binds
pattern :: Env -> Can.Pattern -> ([Spot ModuleName.Canonical], Locals)
pattern env (A.At region pat) =
  let
    range = Index.rangeOf region
    nodeType = Map.lookup (Recorder.patKey region pat) (Readout._nodes (_typed env))
    binder name at tipe =
      let printed = fmap (typeText env) tipe in
      ( spot at name printed (Here at), Map.singleton name (at, printed) )
  in
  case pat of
    Can.PAnything -> none
    Can.PVar name -> binder (N.toChars name) range nodeType
    Can.PRecord fields ->
      let
        fieldType field =
          case fmap Readout.strip nodeType of
            Just (Readout.TRecord found _) -> Map.lookup field found
            _ -> Nothing
        one field =
          let chars = N.toChars field in
          binder chars (findName (_lines env) range chars) (fieldType field)
        results = map one fields
      in
      (concatMap fst results, Map.unions (map snd results))
    Can.PAlias inner name ->
      let
        chars = N.toChars name
        (found, bound) = pattern env inner
        (more, alias) = binder chars (findLast (_lines env) range chars) nodeType
      in
      (found ++ more, Map.union alias bound)
    Can.PUnit -> none
    Can.PPair a b -> both [ a, b ]
    Can.PTriple a b c -> both [ a, b, c ]
    Can.PList items -> both items
    Can.PCons a b -> both [ a, b ]
    Can.PBool _ _ -> none
    Can.PChr _ -> none
    Can.PStr _ -> none
    Can.PInt _ -> none
    Can.PCtor home tipe union name _ args ->
      let
        (found, bound) = both (map (\(Can.PatternCtorArg _ _ p) -> p) args)
      in
      (spot range (N.toChars name) (Just (ctorText env home tipe union name)) (There home (N.toChars name)) ++ found, bound)
  where
    none = ([], Map.empty)
    both ps = bindAll env ps


-- | `H.helper` is the name `helper`: the qualifier is not part of it
nameOnly :: Range -> [Char] -> Range
nameOnly range@(Range sr sc er ec) name =
  if sr == er && '$' `notElem` name then Range sr (max sc (ec - length name)) er ec else range


-- | the type of a constructor in a pattern: its argument types to its union
ctorText :: Env -> ModuleName.Canonical -> T.Name -> Can.Union -> N.Name -> [Char]
ctorText env home tipe (Can.Union vars alts _ _) name =
  let
    args = concat [ types | Can.Ctor found _ _ types <- alts, found == name ]
    result = Can.TType home tipe (map Can.TVar vars)
  in
  signature env (N.toChars name) (foldr Can.TLambda result args)


expr :: Env -> Locals -> Can.Expr -> [Spot ModuleName.Canonical]
expr env locals (A.At region node) =
  let
    range = Index.rangeOf region
    go = expr env locals
    -- the type of this use; Nothing when the recorder has none
    instanceType = Map.lookup (Recorder.exprKey region node) (Readout._nodes (_typed env))
    global home name scheme =
      let
        chars = N.toChars name
        here = fmap (\t -> signature env (maybe chars id (shown chars)) (canOf t)) instanceType
        texts =
          case (here, scheme) of
            (Just i, Just s) -> Just (if i == s then s else i ++ "\n```\n\n```elm\n" ++ s)
            (Nothing, _) -> scheme
            (_, Nothing) -> here
      in
      spot (nameOnly range chars) chars texts (There home chars)
    use home name (Can.Forall _ t) =
      global home name (Just (signature env (N.toChars name) t))
  in
  case node of
    Can.VarLocal name ->
      case Map.lookup (N.toChars name) locals of
        Just (at, printed) -> spot range (N.toChars name) (maybe printed (Just . typeText env) instanceType) (Here at)
        Nothing -> []

    Can.VarTopLevel home name ->
      global home name (fmap (annotationText env (N.toChars name)) (Map.lookup name (_annotations env)))

    Can.VarForeign home name annotation -> use home name annotation
    Can.VarCtor _ home name _ annotation -> use home name annotation
    Can.VarDebug home name annotation -> use home name annotation
    Can.VarOperator _ home name annotation -> use home name annotation
    Can.VarKernel _ _ -> []
    Can.Chr _ -> []
    Can.Str _ -> []
    Can.Int _ -> []
    Can.Float _ -> []
    Can.List items -> concatMap go items
    Can.Negate a -> go a
    Can.Binop _ _ _ _ a b -> go a ++ go b
    Can.Lambda args body -> patternsThen env locals args body
    Can.Call f args -> go f ++ concatMap go args
    Can.If branches final -> concatMap (\(c, t) -> go c ++ go t) branches ++ go final
    Can.Let def body ->
      let (found, bound) = letDefs env locals [ def ] in
      found ++ expr env bound body
    Can.LetRec defs body ->
      let (found, bound) = letDefs env locals defs in
      found ++ expr env bound body
    Can.LetDestruct pat value body ->
      let (found, bound) = pattern env pat in
      found ++ go value ++ expr env (Map.union bound locals) body
    Can.Case scrutinee branches ->
      go scrutinee ++ concatMap (\(Can.CaseBranch pat body) ->
        let (found, bound) = pattern env pat in found ++ expr env (Map.union bound locals) body) branches
    Can.Accessor _ -> []
    Can.Access record _ -> go record
    Can.Update _ record fields -> go record ++ concatMap (\(Can.FieldUpdate _ value) -> go value) (Map.elems fields)
    Can.Record fields -> concatMap go (Map.elems fields)
    Can.Unit -> []
    Can.Pair a b -> go a ++ go b
    Can.Triple a b c -> go a ++ go b ++ go c
    Can.Shader _ _ -> []


-- | the definitions of a `let` (one group): all of them are in scope in all their bodies
letDefs :: Env -> Locals -> [Can.Def] -> ([Spot ModuleName.Canonical], Locals)
letDefs env locals defs =
  let
    one def =
      let
        A.At region name = defName def
        range = Index.rangeOf region
        printed = fmap (typeText env) (Map.lookup (defKey region name) (Readout._defs (_typed env)))
      in
      (N.toChars name, (range, printed))
    named = map one defs
    bound = Map.union (Map.fromList named) locals
    found = concatMap (\(name, (range, printed)) -> spot range name printed (Here range)) named
  in
  (found ++ concatMap (defBody env bound) defs, bound)


defKey :: A.Region -> N.Name -> DefKey
defKey =
  Recorder.defKey



-- PLACES OF NAMES


-- | the place of the first field of this name: a record pattern holds only names, commas, braces and comments
findName :: [[Char]] -> Range -> [Char] -> Range
findName sourceLines range name =
  case places sourceLines range name of
    found : _ -> found
    [] -> range


findLast :: [[Char]] -> Range -> [Char] -> Range
findLast sourceLines range name =
  case places sourceLines range name of
    [] -> range
    found -> last found


places :: [[Char]] -> Range -> [Char] -> [Range]
places sourceLines (Range sr sc er ec) name =
  [ Range row col row (col + length name)
  | (row, col, word) <- wordsOf 0 (concat
      [ [ (row, col, c) | (col, c) <- zip [ 1 .. ] line, row > sr || col >= sc, row < er || col < ec ] ++ [ (row, 0, '\n') ]
      | (row, line) <- zip [ sr .. er ] (drop (sr - 1) sourceLines)
      ])
  , word == name
  ]


-- | the words of the text outside comments and literals, each with its place; `depth` is that of the block comments
wordsOf :: Int -> [(Int, Int, Char)] -> [(Int, Int, [Char])]
wordsOf depth chars =
  case chars of
    [] -> []
    (_, _, '{') : (_, _, '-') : rest -> wordsOf (depth + 1) rest
    (_, _, '-') : (_, _, '}') : rest | depth > 0 -> wordsOf (depth - 1) rest
    _ : rest | depth > 0 -> wordsOf depth rest
    (_, _, '-') : (_, _, '-') : rest -> wordsOf depth (dropWhile (\(_, _, c) -> c /= '\n') rest)
    (_, _, c) : rest | c == '"' || c == '\'' -> wordsOf depth (afterQuote c rest)
    (row, col, c) : rest
      | isWord c ->
          let (more, after) = span (\(_, _, d) -> isWord d || d == '\'') rest in
          (row, col, c : map (\(_, _, d) -> d) more) : wordsOf depth after
      | otherwise -> wordsOf depth rest


afterQuote :: Char -> [(Int, Int, Char)] -> [(Int, Int, Char)]
afterQuote quote chars =
  case chars of
    [] -> []
    (_, _, '\\') : _ : rest -> afterQuote quote rest
    (_, _, c) : rest -> if c == quote then rest else afterQuote quote rest


isWord :: Char -> Bool
isWord c =
  c == '_' || Char.isAlphaNum c



-- TYPES AS TEXT


annotationText :: Env -> [Char] -> Can.Annotation -> [Char]
annotationText env name (Can.Forall _ tipe) =
  signature env (maybe name id (shown name)) tipe


-- | `name : type` wrapped as the compiler's messages wrap it
signature :: Env -> [Char] -> Can.Type -> [Char]
signature env name tipe =
  D.toString (D.hang 4 (D.sep [ D.fromChars (name ++ " :"), RT.canToDoc (_localizer env) RT.None tipe ]))


-- | a type of the recorder, with its variables named as Elm names them
typeText :: Env -> Readout.TType -> [Char]
typeText env tipe =
  D.toString (RT.canToDoc (_localizer env) RT.None (canOf tipe))


canOf :: Readout.TType -> Can.Type
canOf tipe =
  toCan (names (Readout.tvars tipe)) tipe


-- | the unique names `base#n`: a name written in the source keeps it, others become a, b, ... and number, number1, ...
names :: [([Char], Readout.Kind)] -> Map.Map [Char] [Char]
names found =
  let
    step (table, used) (unique, _) =
      if Map.member unique table
        then (table, used)
        else
          let
            base = takeWhile (/= '#') unique
            -- one more numbered name than there are used ones: one of them is free
            numbers = [ 1 .. length used + 1 ] :: [Int]
            candidates =
              if base == "t"
                then [ [ c ] | c <- ['a' .. 'z'] ] ++ [ "a" ++ show n | n <- numbers ]
                else base : [ base ++ show n | n <- numbers ]
            chosen = maybe base id (List.find (`notElem` used) candidates)
          in
          (Map.insert unique chosen table, chosen : used)
    -- the names written in the source come first, so that no other variable takes one of them
    written (unique, _) = takeWhile (/= '#') unique /= "t"
    (first, others) = List.partition written found
  in
  fst (List.foldl' step (Map.empty, []) (first ++ others))


toCan :: Map.Map [Char] [Char] -> Readout.TType -> Can.Type
toCan table tipe =
  case tipe of
    Readout.TCon home name args -> Can.TType home name (map go args)
    Readout.TFun a b -> Can.TLambda (go a) (go b)
    Readout.TRecord fields ext ->
      let
        extension =
          case ext of
            Just (Readout.TVar n _ _) -> Just (var n T.Any)
            _ -> Nothing
      in
      Can.TRecord (Map.map (\t -> Can.FieldType 0 (go t)) fields) extension
    Readout.TUnit -> Can.TUnit
    Readout.TPair a b -> Can.TPair (go a) (go b)
    Readout.TTriple a b c -> Can.TTriple (go a) (go b) (go c)
    Readout.TVar n kind _ -> Can.TVar (var n (constraint kind))
    Readout.TAlias home name args real ->
      Can.TAlias home name [ (var n T.Any, go t) | (n, t) <- args ] (Can.Filled (go real))
    Readout.TRef _ -> Can.TVar (T.Var (S.fromChars "a") T.Any)
    Readout.TError -> Can.TVar (T.Var (S.fromChars "?") T.Any)
  where
    go = toCan table
    var n c = T.Var (S.fromChars (Map.findWithDefault (takeWhile (/= '#') n) n table)) c


constraint :: Readout.Kind -> T.Constraint
constraint kind =
  case kind of
    Readout.KAny -> T.Any
    Readout.KNumber -> T.Number
    Readout.KComparable -> T.Comparable
    Readout.KAppendable -> T.Appendable
    Readout.KCompAppend -> T.CompAppend



-- DEFINITIONS


-- | the definitions of a parsed module by name: the region of the name and the row that its doc comment is above (a constructor's
-- is its type's). Constructors come before types and aliases: a use of `Id` in an expression or pattern is the constructor.
definitions :: Src.Module -> [([Char], (Range, Int))]
definitions (Src.Module _ _ _ _ values unions aliases _ effects) =
  let
    row (A.At region _) = let Range r _ _ _ = Index.rangeOf region in r
    at name located@(A.At region _) = (name, (Index.rangeOf region, row located))
    value (A.At _ (Src.Value named@(A.At _ name) _ _ _)) = at (N.toChars name) named
    ctor (A.At _ (Src.Union named _ ctors)) =
      [ (N.toChars c, (Index.rangeOf region, row named)) | (A.At region c, _) <- ctors ]
    union (A.At _ (Src.Union named@(A.At _ name) _ _)) = at (T.nameToChars name) named
    alias (A.At _ (Src.Alias named@(A.At _ name) _ _)) = at (T.nameToChars name) named
    ports =
      case effects of
        Src.Ports found -> [ at (N.toChars name) located | Src.Port located@(A.At _ name) _ <- found ]
        _ -> []
  in
  map value values ++ concatMap ctor unions ++ map union unions ++ map alias aliases ++ ports
