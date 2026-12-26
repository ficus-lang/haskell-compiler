{-# OPTIONS_GHC -fno-warn-name-shadowing -fno-warn-incomplete-uni-patterns #-}
{-# LANGUAGE BangPatterns, OverloadedStrings, QuasiQuotes #-}
module Repl
  ( Flags(..)
  , run
  --
  , Lines(..)
  , Input(..)
  , Prefill(..)
  , CategorizedInput(..)
  , categorize
  --
  , State(..)
  , Output(..)
  , toByteString
  )
  where


import Prelude hiding (lines, read)
import qualified Data.ByteString as BS
import qualified Data.ByteString.Builder as B
import qualified Data.ByteString.Char8 as BSC
import qualified Data.ByteString.Lazy as LBS
import qualified Data.ByteString.UTF8 as BS_UTF8
import qualified Data.Char as Char
import qualified Data.List as List
import qualified Data.Map as Map
import qualified System.Exit as Exit
import qualified System.IO as IO

import qualified String as S

import qualified AST.Source as Src
import qualified AST.Prim.Module as Module
import qualified AST.Prim.Name as N
import qualified AST.Prim.TypeName as T
import qualified Firmiana.Dist as Dist
import qualified Parse.Expression as PE
import qualified Parse.Declaration as PD
import qualified Parse.Module as PM
import qualified Parse.Primitives as P
import qualified Parse.RangeSugar as RangeSugar
import qualified Parse.Space as PS
import qualified Parse.Type as PT
import qualified Parse.Variable as PV
import Parse.Primitives (Cursor)
import qualified Reporting.Annotation as A
import Reporting.Doc ((<+>))
import qualified Reporting.Doc as D
import qualified Reporting.Error.Syntax as ES
import qualified Reporting.Render.Code as Code
import qualified Reporting.Report as Report
import qualified ReplEval
import qualified ReplInput



-- RUN


data Flags =
  Flags
    { _maybeInterpreter :: Maybe FilePath
    , _noColors :: Bool
    }


run :: () -> Flags -> IO ()
run () flags =
  do  printWelcomeMessage
      exitCode <-
        ReplInput.withReader $ \reader ->
          do  env <- ReplEval.initEnv (_maybeInterpreter flags) (_noColors flags)
              loop reader env initialState
      Exit.exitWith exitCode



-- WELCOME


-- WIN-FIX1: Firmiana and its own version (Firmiana.Dist), 80 columns as Elm's; no link (Elm's page is about Elm's repl, and the guide in
-- docs/guide has no section on the repl yet)
printWelcomeMessage :: IO ()
printWelcomeMessage =
  let
    vsn = Dist.firmianaVersion
    title = "Firmiana" <+> D.fromChars vsn
    dashes = replicate (68 - length vsn) '-'
  in
  D.toAnsi IO.stdout $
    D.vcat
      [ D.black "----" <+> D.dullcyan title <+> D.black (D.fromChars dashes)
      , D.black $ D.fromChars "Say :help for help and :exit to exit!"
      , D.black "--------------------------------------------------------------------------------"
      , D.empty
      ]



-- LOOP


data Outcome
  = Loop State
  | End Exit.ExitCode


loop :: ReplInput.Reader -> ReplEval.Env -> State -> IO Exit.ExitCode
loop reader env state =
  do  ReplInput.setCompletions reader (completions state)
      input <- readInput reader
      outcome <- eval env state input
      case outcome of
        Loop newState ->
          loop reader env newState

        End exitCode ->
          return exitCode



-- READ


data Input
  = Import Module.Name BS.ByteString
  | Type T.Name BS.ByteString
  | Port
  | Decl N.Name BS.ByteString
  | Expr BS.ByteString
  --
  | Reset
  | Exit
  | Skip
  | Help (Maybe String)


-- Ctrl+C drops what was typed, also the lines before the last of a multi-line input; Ctrl+D ends the session at the first line and drops
-- the input at a later one
readInput :: ReplInput.Reader -> IO Input
readInput reader =
  do  line <- ReplInput.readLine reader "> "
      case line of
        ReplInput.Interrupted ->
          return Skip

        ReplInput.EndOfInput ->
          return Exit

        ReplInput.Typed chars ->
          do  let lines = Lines (stripLegacyBackslash chars) []
              cat <- categorize lines
              case cat of
                Done input -> return input
                Continue p -> readMore reader lines p


readMore :: ReplInput.Reader -> Lines -> Prefill -> IO Input
readMore reader previousLines prefill =
  do  line <- ReplInput.readLineWith reader "| " (renderPrefill prefill)
      case line of
        ReplInput.Interrupted ->
          return Skip

        ReplInput.EndOfInput ->
          return Skip

        ReplInput.Typed chars ->
          do  let lines = addLine (stripLegacyBackslash chars) previousLines
              cat <- categorize lines
              case cat of
                Done input -> return input
                Continue p -> readMore reader lines p


-- For compatibility with 0.19.0 such that readers of "Programming Elm" by @jfairbank
-- can get through the REPL section successfully.
--
-- TODO: remove stripLegacyBackslash in next MAJOR release
--
stripLegacyBackslash :: [Char] -> [Char]
stripLegacyBackslash chars =
  case chars of
    [] ->
      []

    _:_ ->
      if last chars == '\\'
      then init chars
      else chars


data Prefill
  = Indent
  | DefStart N.Name


renderPrefill :: Prefill -> String
renderPrefill lineStart =
  case lineStart of
    Indent ->
      "  "

    DefStart name ->
      N.toChars name ++ " "



-- LINES


data Lines =
  Lines
    { _prevLine :: String
    , _revLines :: [String]
    }


addLine :: [Char] -> Lines -> Lines
addLine line (Lines x xs) =
  Lines line (x:xs)


isBlank :: Lines -> Bool
isBlank (Lines prev rev) =
  null rev && all (==' ') prev


isSingleLine :: Lines -> Bool
isSingleLine (Lines _ rev) =
  null rev


endsWithBlankLine :: Lines -> Bool
endsWithBlankLine (Lines prev _) =
  all (==' ') prev


linesToByteString :: Lines -> BS_UTF8.ByteString
linesToByteString (Lines prev rev) =
  BS_UTF8.fromString (unlines (reverse (prev:rev)))


getFirstLine :: Lines -> String
getFirstLine (Lines x xs) =
  case xs of
    []   -> x
    y:ys -> getFirstLine (Lines y ys)




-- CATEGORIZE INPUT


data CategorizedInput
  = Done Input
  | Continue Prefill


categorize :: Lines -> IO CategorizedInput
categorize lines
  | isBlank lines                    = pure $ Done Skip
  | startsWithColon lines            = pure $ Done (toCommand lines)
  | startsWithKeyword "import" lines = attemptImport lines
  | otherwise                        = attemptDeclOrExpr lines


attemptImport :: Lines -> IO CategorizedInput
attemptImport lines =
  let
    src = linesToByteString lines
    parser = P.specialize (\_ _ -> ()) PM.chompImport
  in
  do  result <- P.fromByteString parser (\_ -> ()) src
      case result of
        Right (Src.Import (A.At _ name) _ _) -> return $ Done (Import name src)
        Left ()                              -> ifFail lines (Import (Module.fromString [S.ascii|ERR|]) src)


ifFail :: Lines -> Input -> IO CategorizedInput
ifFail lines input =
  pure $
    if endsWithBlankLine lines
    then Done input
    else Continue Indent


ifDone :: Lines -> Input -> IO CategorizedInput
ifDone lines input =
  pure $
    if isSingleLine lines || endsWithBlankLine lines
    then Done input
    else Continue Indent


attemptDeclOrExpr :: Lines -> IO CategorizedInput
attemptDeclOrExpr lines =
  let
    src = linesToByteString lines
    -- REPL-FMN: `a .. b` as in a .fmn file (Parse.RangeSugar)
    exprParser = RangeSugar.withFirmiana True (P.specialize (toExprPosition src) PE.expression)
    declParser = RangeSugar.withFirmiana True (P.specialize (toDeclPosition src) PD.declaration)
  in
  do  dResult <- P.fromByteString declParser endFailure src
      case dResult of
        Right ((decl, _), _) ->
          case decl of
            PD.Value _ (A.At _ (Src.Value (A.At _ name) _ _ _)) -> ifDone lines (Decl name src)
            PD.Union _ (A.At _ (Src.Union (A.At _ name) _ _  )) -> ifDone lines (Type name src)
            PD.UnionWith _ (A.At _ (Src.Union (A.At _ name) _ _  )) _ -> ifDone lines (Type name src)
            PD.Alias _ (A.At _ (Src.Alias (A.At _ name) _ _  )) -> ifDone lines (Type name src)
            PD.Port  _ _                                        -> pure $ Done Port

        Left (Failure declPosition declRange)
          | declRange -> pure $ Done (Decl [N.ascii|ERR|] src)
          | startsWithKeyword "type" lines -> ifFail lines (Type (T.nameFromString [S.ascii|ERR|]) src)
          | startsWithKeyword "port" lines -> pure $ Done Port
          | otherwise ->
              do  eResult <- P.fromByteString exprParser endFailure src
                  case eResult of
                    Right _ ->
                      ifDone lines (Expr src)

                    Left (Failure _ True) ->
                      pure $ Done (Expr src)

                    Left (Failure exprPosition False) ->
                      if exprPosition >= declPosition then
                        ifFail lines (Expr src)
                      else
                        do  tResult <- P.fromByteString annotation (\_ -> ()) src
                            case tResult of
                              Right name -> pure $ Continue (DefStart name)
                              Left ()    -> ifFail lines (Decl [N.ascii|ERR|] src)


startsWithColon :: Lines -> Bool
startsWithColon lines =
  case dropWhile (==' ') (getFirstLine lines) of
    [] -> False
    c:_ -> c == ':'


toCommand :: Lines -> Input
toCommand lines =
  case drop 1 $ dropWhile (==' ') (getFirstLine lines) of
    "reset" -> Reset
    "exit"  -> Exit
    "quit"  -> Exit
    "help"  -> Help Nothing
    rest    -> Help (Just (takeWhile (/=' ') rest))


startsWithKeyword :: [Char] -> Lines -> Bool
startsWithKeyword keyword lines =
  let
    line = getFirstLine lines
  in
  List.isPrefixOf keyword line &&
    case drop (length keyword) line of
      [] -> True
      c:_ -> not (Char.isAlphaNum c)


data Failure =
  Failure A.Position Bool


endFailure :: Cursor -> Failure
endFailure c =
  Failure (A.Position c) False


toExprPosition :: BS.ByteString -> ES.Expr -> Cursor -> Failure
toExprPosition src expr cur =
  let
    decl = ES.DeclDef N.replValueToPrint (ES.DeclDefBody expr cur) cur
  in
  toDeclPosition src decl cur


toDeclPosition :: BS.ByteString -> ES.Decl -> Cursor -> Failure
toDeclPosition src decl c =
  let
    err = ES.ParseError (ES.Declarations decl c)
    report = ES.toReport (Code.toSource src) err

    !(Report.Report title (A.Region cur _) _ _) = report
  in
  -- REPL-FMN: more lines cannot repair `[a .. b]`
  Failure (A.Position cur) (title == "RANGE IN A LIST")


annotation :: P.Parser () N.Name
annotation =
  do  name <- PV.lower N.fromAddr err
      PS.chompAndCheckIndent err_ err
      P.word1 0x3A {-:-} err
      PS.chompAndCheckIndent err_ err
      (_, _) <- P.specialize err_ PT.expression
      PS.checkFreshLine err
      return name
  where
    err :: Cursor -> ()
    err _ = ()

    err_ :: a -> Cursor -> ()
    err_ _ _ = ()



-- STATE


data State =
  State
    { _imports :: Map.Map Module.Name B.Builder
    , _types :: Map.Map T.Name B.Builder
    , _decls :: Map.Map N.Name B.Builder
    }


initialState :: State
initialState =
  State Map.empty Map.empty Map.empty



-- EVAL


eval :: ReplEval.Env -> State -> Input -> IO Outcome
eval env state@(State imports types decls) input =
  ReplInput.cancellable (putStrLn "<cancelled>" >> return (Loop state)) $
  case input of
    Skip ->
      return (Loop state)

    Exit ->
      return (End Exit.ExitSuccess)

    Reset ->
      do  putStrLn "<reset>"
          return (Loop initialState)

    Help maybeUnknownCommand ->
      do  putStrLn (toHelpMessage maybeUnknownCommand)
          return (Loop state)

    Import name src ->
      do  let newState = state { _imports = Map.insert name (B.byteString src) imports }
          Loop <$> attemptEval env state newState OutputNothing

    Type name src ->
      do  let newState = state { _types = Map.insert name (B.byteString src) types }
          Loop <$> attemptEval env state newState OutputNothing

    Port ->
      do  putStrLn "I cannot handle port declarations."
          return (Loop state)

    Decl name src ->
      do  let newState = state { _decls = Map.insert name (B.byteString src) decls }
          Loop <$> attemptEval env state newState (OutputDecl name)

    Expr src ->
      Loop <$> attemptEval env state state (OutputExpr src)



-- ATTEMPT EVAL


data Output
  = OutputNothing
  | OutputDecl N.Name
  | OutputExpr BS.ByteString


attemptEval :: ReplEval.Env -> State -> State -> Output -> IO State
attemptEval env oldState newState output =
  do  counts <- ReplEval.evaluateIn env (toByteString newState output) (toPrintName output)
      return (if counts then newState else oldState)



-- TO BYTESTRING


toByteString :: State -> Output -> BS.ByteString
toByteString (State imports types decls) output =
  LBS.toStrict $ B.toLazyByteString $
    mconcat
      [ "module ", Module.toBuilder Module.repl, " exposing (..)\n"
      , Map.foldr mappend mempty imports
      , Map.foldr mappend mempty types
      , Map.foldr mappend mempty decls
      , outputToBuilder output
      ]


outputToBuilder :: Output -> B.Builder
outputToBuilder output =
  N.toBuilder N.replValueToPrint <> " =" <>
  case output of
    OutputNothing ->
      " ()\n"

    OutputDecl _ ->
      " ()\n"

    OutputExpr expr ->
      foldr (\line rest -> "\n  " <> B.byteString line <> rest) "\n" (BSC.lines expr)



-- TO PRINT NAME


toPrintName :: Output -> Maybe N.Name
toPrintName output =
  case output of
    OutputNothing   -> Nothing
    OutputDecl name -> Just name
    OutputExpr _    -> Just N.replValueToPrint



-- HELP MESSAGES


toHelpMessage :: Maybe String -> String
toHelpMessage maybeBadCommand =
  case maybeBadCommand of
    Nothing ->
      genericHelpMessage

    Just command ->
      "I do not recognize the :" ++ command ++ " command. " ++ genericHelpMessage


genericHelpMessage :: String
genericHelpMessage =
  "Valid commands include:\n\
  \\n\
  \  :exit    Exit the REPL\n\
  \  :help    Show this information\n\
  \  :reset   Clear all previous imports and definitions\n\
  \\n\
  \More info at " ++ D.makeLink "repl" ++ "\n"



-- COMPLETION


-- | What the Tab key completes, in the order that Haskeline shows it: names, types, imports (these end the word), commands
completions :: State -> [(String, Bool)]
completions (State imports types decls) =
  map (\name -> (S.toChars (N.toString name), False)) (Map.keys decls)
  ++ map (\name -> (S.toChars (T.nameToString name), False)) (Map.keys types)
  ++ map (\name -> (S.toChars (Module.toString name), True)) (Map.keys imports)
  ++ map (\name -> (S.toChars name, False)) (Map.keys commands)


commands :: Map.Map S.String ()
commands =
  Map.fromList
    [ ([S.ascii|:exit|], ())
    , ([S.ascii|:quit|], ())
    , ([S.ascii|:reset|], ())
    , ([S.ascii|:help|], ())
    ]
