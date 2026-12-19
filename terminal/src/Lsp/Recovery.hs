module Lsp.Recovery
  ( Checked(..)
  , Outcome(..)
  , check
  , report
  )
  where

-- L4 (docs/notes/L4.md): the check of a module that Parse.Recover put together. A declaration with an error is replaced by its
-- stub, then by blank lines, and the module is checked again, so that the others still get an index. An error that only comes from
-- a declaration that was left out is not reported.

import qualified Data.ByteString as BS
import qualified Data.ByteString.Builder as B
import qualified Data.ByteString.UTF8 as BU
import qualified Data.List as List
import qualified Data.Map as Map
import qualified Data.NonEmptyList as NE
import qualified Data.OneOrMore as OneOrMore

import qualified AST.Canonical as Can
import qualified AST.Prim.Module as Module
import qualified AST.Prim.Name as N
import qualified AST.Prim.TypeName as T
import qualified AST.Source as Src
import qualified Canonicalize.Mode as Mode
import qualified Compile
import qualified Elm.Interface as I
import qualified Elm.Package as Pkg
import qualified File
import qualified Json.Encode as E
import Json.Encode ((==>))
import qualified Parse.Recover as Recover
import qualified Reporting.Annotation as A
import qualified Reporting.Error as Error
import qualified Reporting.Error.Canonicalize as Naming
import qualified Reporting.Error.Syntax as Syntax
import qualified Reporting.Render.Code as Code
import qualified Reporting.Report as Report
import qualified Type.Readout as Readout


data Checked =
  Checked Src.Module Can.Module (Map.Map N.Name Can.Annotation) Readout.Typed


-- | the text that checked, its lines that are not of the file and what the checks gave (Nothing: it never checked); the errors
data Outcome =
  Outcome (Maybe ([Char], [(Int, Int)], Checked)) [Error.Error]


data Context =
  Context
    { _parse :: BS.ByteString -> IO (Either Syntax.Error Src.Module)
    , _prepare :: Src.Module -> Src.Module
    , _mode :: Mode.Mode
    , _pkg :: Pkg.Name
    , _ifaces :: Map.Map Module.Name I.Interface
    , _recovery :: Recover.Recovery
    , _bytes :: BS.ByteString
    }


check
  :: (BS.ByteString -> IO (Either Syntax.Error Src.Module))
  -> (Src.Module -> Src.Module)
  -> Mode.Mode
  -> Pkg.Name
  -> Map.Map Module.Name I.Interface
  -> Recover.Recovery
  -> Map.Map Int [[Char]]              -- the replaced pieces, by first line
  -> Src.Module
  -> IO Outcome
check parse prepare mode pkg ifaces recovery replaced modul =
  let bytes = BU.fromString (Recover.assemble recovery Map.empty) in
  loop (Context parse prepare mode pkg ifaces recovery bytes) replaced modul []


loop :: Context -> Map.Map Int [[Char]] -> Src.Module -> [Error.Error] -> IO Outcome
loop context@(Context _ _ mode pkg ifaces recovery _) replaced modul found =
  let open = exposingAll modul in
  case Compile.canonicalize mode pkg ifaces open of
    Left (Error.BadNames errors) ->
      let
        unknown = leftOut recovery replaced
        judge e = (Error.BadNames (OneOrMore.one e), comesFrom unknown e)
      in
      retry context replaced found (map judge (OneOrMore.destruct (:) errors))

    Left other ->
      retry context replaced found [ (other, False) ]

    Right canonical ->
      case Compile.typeCheckTyped ifaces open canonical of
        Left (Error.BadTypes localizer (NE.List first others)) ->
          retry context replaced found [ (Error.BadTypes localizer (NE.List e []), False) | e <- first : others ]

        Left other ->
          retry context replaced found [ (other, False) ]

        Right (annotations, typed) ->
          let
            excluded = [ (from, to) | Recover.Piece from to _ <- map (pieceFrom recovery) (Map.keys replaced) ]
          in
          return (Outcome (Just (Recover.assemble recovery replaced, excluded, Checked open canonical annotations typed)) found)


-- | each error with whether it only comes from a declaration that was left out
retry :: Context -> Map.Map Int [[Char]] -> [Error.Error] -> [(Error.Error, Bool)] -> IO Outcome
retry context@(Context parse prepare _ _ _ recovery bytes) replaced found errors =
  do  let now = found ++ [ e | (e, False) <- errors ]
      let lines_ = concatMap (errorLines bytes . fst) errors
      let targets = List.nub [ from | line <- lines_, Just (Recover.Piece from _ _) <- [ Recover.pieceAt recovery line ] ]
      next <- raise context replaced targets
      if next == replaced
        then return (Outcome Nothing now)
        else
          do  result <- parse (BU.fromString (Recover.assemble recovery next))
              case result of
                Left _ -> return (Outcome Nothing now)
                Right modul -> loop context next (prepare modul) now


-- | a piece gets its stub; one that has it gets blank lines
raise :: Context -> Map.Map Int [[Char]] -> [Int] -> IO (Map.Map Int [[Char]])
raise context@(Context parse _ _ _ _ recovery@(Recover.Recovery header _ _) _) replaced targets =
  case targets of
    [] ->
      return replaced

    from : rest ->
      do  let piece = pieceFrom recovery from
          body <-
            if Map.member from replaced
              then return (Recover.blank piece)
              else fmap (maybe (Recover.blank piece) id) (Recover.stubFor parse header piece)
          raise context (Map.insert from body replaced) rest


pieceFrom :: Recover.Recovery -> Int -> Recover.Piece
pieceFrom recovery from =
  maybe (Recover.Piece from from []) id (Recover.pieceAt recovery from)


errorLines :: BS.ByteString -> Error.Error -> [Int]
errorLines bytes e =
  [ fst (A.toEditorRowCol start)
  | Report.Report _ (A.Region start _) _ _ <- take 1 (NE.toList (Error.toReports (Code.toSource bytes) e))
  ]


-- | the exports and the module's documentation say nothing about the declarations, and may name one that is left out
exposingAll :: Src.Module -> Src.Module
exposingAll (Src.Module name _ docs imports values unions aliases infixes effects) =
  Src.Module name (A.At A.zero Src.Open) docs imports values unions aliases infixes effects



-- WHAT IS LEFT OUT


-- | the names that are not there: the values and types of blank pieces, the constructors and members of every replaced one
leftOut :: Recover.Recovery -> Map.Map Int [[Char]] -> Recover.Names
leftOut recovery replaced =
  let
    named =
      [ (Recover.namesOf piece, body == Recover.blank piece)
      | (from, body) <- Map.toList replaced
      , let piece = pieceFrom recovery from
      ]
  in
  Recover.Names
    (concat [ values | (Recover.Names values _ _, True) <- named ])
    (concat [ types | (Recover.Names _ types _, _) <- named ])
    (concat [ ctors | (Recover.Names _ _ ctors, _) <- named ])


comesFrom :: Recover.Names -> Naming.Error -> Bool
comesFrom (Recover.Names values types ctors) e =
  case e of
    Naming.NotFoundVar _ Nothing name _ -> elem (N.toChars name) values
    Naming.NotFoundVar _ (Just prefix) _ _ -> elem (Module.prefixToChars prefix) types      -- `Type.member`
    Naming.NotFoundType _ Nothing name _ -> elem (T.nameToChars name) types
    Naming.NotFoundVariant _ Nothing name _ -> elem (N.toChars name) ctors
    Naming.NotFoundMember _ tipe _ _ -> elem tipe types
    Naming.NotFoundAttached _ _ attached _ -> any (\tipe -> elem tipe types) attached
    _ -> False



-- THE REPORT


-- | `--report=json` text for the file: the syntax error of each broken piece, then the errors of the check
report :: Module.Name -> FilePath -> BS.ByteString -> Recover.Recovery -> [Error.Error] -> B.Builder
report name path bytes (Recover.Recovery _ _ broken) found =
  let
    errors = [ Error.BadSyntax problem | (_, problem) <- broken ] ++ found
  in
  E.encodeUgly $ E.object
    [ "type" ==> E.chars "compile-errors"
    , "errors" ==> E.array [ Error.toJson (Error.Module name path File.zeroTime bytes e) | e <- errors ]
    ]
