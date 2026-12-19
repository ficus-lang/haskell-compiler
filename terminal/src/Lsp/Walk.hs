module Lsp.Walk
  ( spots
  , definitions
  )
  where

-- L2: the spots of a module: every local and top-level name with its type and where it is defined, from the canonical AST (the
-- scope walk) and the types of Type.Readout. Pure.

import qualified Data.List as List
import qualified Data.Map as Map

import qualified AST.Canonical as Can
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
    use home name tipe =
      let chars = N.toChars name in
      spot range chars (Just (signatureOf tipe chars)) (There home chars)
    signatureOf (Can.Forall _ t) chars = signature env chars t
  in
  case node of
    Can.VarLocal name ->
      case Map.lookup (N.toChars name) locals of
        Just (at, printed) -> spot range (N.toChars name) printed (Here at)
        Nothing -> []

    Can.VarTopLevel home name ->
      let chars = N.toChars name in
      spot range chars (fmap (annotationText env chars) (Map.lookup name (_annotations env))) (There home chars)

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


-- | the first place of a whole word in a range (record patterns have one region for all their fields)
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
  | (row, line) <- zip [ sr .. er ] (drop (sr - 1) sourceLines)
  , (col, before, rest) <- zip3 [ 1 .. ] (' ' : line) (List.tails line)
  , name `List.isPrefixOf` rest
  , not (isWord before)
  , not (any isWord (take 1 (drop (length name) rest)))
  , row > sr || col >= sc
  , row < er || col < ec
  ]


isWord :: Char -> Bool
isWord c =
  c == '_' || c `elem` (['a' .. 'z'] ++ ['A' .. 'Z'] ++ ['0' .. '9'])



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
  D.toString (RT.canToDoc (_localizer env) RT.None (toCan (names (Readout.tvars tipe)) tipe))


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
  in
  fst (List.foldl' step (Map.empty, []) found)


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


-- | the definitions of a parsed module by name, with the region of the name: values, types, constructors, aliases, ports
definitions :: Src.Module -> [([Char], Range)]
definitions (Src.Module _ _ _ _ values unions aliases _ effects) =
  let
    at name (A.At region _) = (name, Index.rangeOf region)
    value (A.At _ (Src.Value named@(A.At _ name) _ _ _)) = at (N.toChars name) named
    union (A.At _ (Src.Union named@(A.At _ name) _ ctors)) =
      at (T.nameToChars name) named : [ at (N.toChars ctor) located | (located@(A.At _ ctor), _) <- ctors ]
    alias (A.At _ (Src.Alias named@(A.At _ name) _ _)) = at (T.nameToChars name) named
    ports =
      case effects of
        Src.Ports found -> [ at (N.toChars name) located | Src.Port located@(A.At _ name) _ <- found ]
        _ -> []
  in
  map value values ++ concatMap union unions ++ map alias aliases ++ ports
