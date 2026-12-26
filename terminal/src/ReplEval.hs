{-# LANGUAGE OverloadedStrings #-}
module ReplEval
  ( Env
  , initEnv
  , evaluateIn
  , child
  )
  where

-- WIN-D4b1: what `repl` does with one input: compile the module that the session so far makes and run its JavaScript. Out of Repl, so that it
-- can run in the process of another command: the translated compiler evaluates each input in a child process, its own executable with the
-- hidden command `__repl-eval` (`child`): the parent keeps the state, the child's exit code says whether the new state counts (0), and a fault
-- of the compiler, or Ctrl+C, loses one input and not the session. The Haskell compiler evaluates in its own process.

import qualified Control.Exception as E
import qualified Data.ByteString.Builder as B
import qualified Data.Map as Map
import qualified System.Directory as Dir
import qualified System.Environment as Env
import qualified System.Exit as Exit
import qualified System.IO as IO
import qualified System.Process as Proc

import qualified File
import qualified Make
import qualified String as S

import qualified AST.Prim.Name as N
import qualified Build
import qualified Elm.Constraint as C
import qualified Elm.Licenses as Licenses
import qualified Elm.Details as Details
import qualified Elm.Outline as Outline
import qualified Elm.Package as Pkg
import qualified Elm.Version as V
import qualified Generate
import qualified Reporting
import qualified Reporting.Exit as Exit
import qualified Reporting.Task as Task
import qualified Root as R
import qualified ReplInput
import qualified WinHost

import Control.Applicative ((<|>))
import qualified Data.ByteString as BS



-- ENV


data Env =
  Env
    { _root :: R.Root
    , _interpreter :: FilePath
    , _ansi :: Bool
    }


initEnv :: Maybe FilePath -> Bool -> IO Env
initEnv maybeAlternateInterpreter noColors =
  do  root <- getRoot
      interpreter <- getInterpreter maybeAlternateInterpreter
      if ReplInput.childEval then keepHomeForChildren else return ()
      return $ Env root interpreter (not noColors)


-- | ELM_HOME alone makes each process say that it is deprecated (on a terminal; Root.warnElmHome, once per process): a child of ours would say it
-- for every input. The home is FIRMIANA_HOME for the children, which is the same folder.
keepHomeForChildren :: IO ()
keepHomeForChildren =
  do  firmianaHome <- Env.lookupEnv "FIRMIANA_HOME"
      elmHome <- Env.lookupEnv "ELM_HOME"
      case (firmianaHome, elmHome) of
        (Nothing, Just home@(_:_)) -> Env.setEnv "FIRMIANA_HOME" home
        (Just "", Just home@(_:_)) -> Env.setEnv "FIRMIANA_HOME" home
        _ -> return ()



-- EVALUATE


-- | The source of the module `Elm_Repl` and the name of what it prints (none for an import, a type). True: the input counts.
evaluateIn :: Env -> BS.ByteString -> Maybe N.Name -> IO Bool
evaluateIn env source maybePrint =
  if ReplInput.childEval
  then inChild env source maybePrint
  else evaluate env source maybePrint


evaluate :: Env -> BS.ByteString -> Maybe N.Name -> IO Bool
evaluate (Env root interpreter ansi) source maybePrint =
  do  result <-
        R.withRootLock root $ \writer stuff ->
        Task.run $
        do  -- REPL-FMN: the modules that Firmiana adds to the core library (Vector, ...), as `make` to JavaScript has them
            _ <- Task.io (Make.writeJsOverlays root)

            details <-
              Task.eio Exit.ReplBadDetails $
                Details.load writer Reporting.silent root stuff

            artifacts <-
              Task.eio id $
                Build.fromRepl writer root stuff details source

            traverse (Task.mapError Exit.ReplBadGenerate . Generate.repl stuff details ansi artifacts) maybePrint

      case result of
        Left exit ->
          do  Exit.toStderr (Exit.replToReport exit)
              return False

        Right Nothing ->
          return True

        Right (Just javascript) ->
          do  exitCode <- interpret interpreter javascript
              case exitCode of
                Exit.ExitSuccess   -> return True
                Exit.ExitFailure _ -> return False


-- | The program is the standard input of the interpreter: a file that is written first (a pipe to a child is not in the translated compiler).
interpret :: FilePath -> B.Builder -> IO Exit.ExitCode
interpret interpreter javascript =
  withTempFile "elm-repl.js" (\handle -> B.hPutBuilder handle javascript) $ \path ->
    do  input <- IO.openFile path IO.ReadMode
        Proc.withCreateProcess ((Proc.proc interpreter []) { Proc.std_in = Proc.UseHandle input }) $ \_ _ _ handle ->
          Proc.waitForProcess handle


withTempFile :: String -> (IO.Handle -> IO ()) -> (FilePath -> IO a) -> IO a
withTempFile template write use =
  do  directory <- Dir.getTemporaryDirectory
      (path, handle) <- IO.openBinaryTempFile directory template
      E.finally
        (do  write handle
             IO.hClose handle
             use path
        )
        (Dir.removeFile path)



-- IN A CHILD


inChild :: Env -> BS.ByteString -> Maybe N.Name -> IO Bool
inChild (Env _ interpreter ansi) source maybePrint =
  do  exe <- Env.getExecutablePath
      withTempFile "firmiana-repl.elm" (\handle -> B.hPutBuilder handle (B.byteString source)) $ \path ->
        do  IO.hFlush IO.stdout
            let args = ["__repl-eval", interpreter, if ansi then "1" else "0", maybe "-" N.toChars maybePrint, path]
            code <- Proc.withCreateProcess ((Proc.proc exe args) { Proc.delegate_ctlc = True }) $ \_ _ _ handle ->
                      Proc.waitForProcess handle
            case code of
              Exit.ExitSuccess ->
                return True

              Exit.ExitFailure n ->
                if WinHost.endedByCtrlC n
                then
                  -- Ctrl+C went to the child as well, which it ended
                  do  putStrLn "<cancelled>"
                      return False
                else
                  return False


-- | The hidden command: interpreter, 1 for colors, the name to print (- for none), the file with the source. Exit code 0 when the input counts.
child :: [String] -> IO ()
child args =
  case args of
    [interpreter, ansi, printName, path] ->
      do  root <- getRoot
          source <- File.readUtf8 path
          let maybePrint = if printName == "-" then Nothing else Just (N.fromString (S.fromChars printName))
          counts <- evaluate (Env root interpreter (ansi == "1")) source maybePrint
          Exit.exitWith (if counts then Exit.ExitSuccess else Exit.ExitFailure 1)

    _ ->
      Exit.exitWith (Exit.ExitFailure 2)



-- GET ROOT


getRoot :: IO R.Root
getRoot =
  do  maybeRoot <- R.findRoot
      case maybeRoot of
        Just root ->
          return root

        Nothing ->
          do  root <- R.getReplTmpRoot
              Dir.createDirectoryIfMissing True (R.src root)
              File.withWriter $ \writer ->
                Outline.write writer root $ Outline.Pkg $
                  Outline.PkgOutline
                    Pkg.dummyName
                    Outline.defaultSummary
                    Licenses.bsd3
                    V.one
                    (Outline.ExposedList [])
                    defaultDeps
                    Map.empty
                    C.defaultElm

              return root


defaultDeps :: Map.Map Pkg.Name C.Constraint
defaultDeps =
  Map.fromList
    [ (Pkg.core, C.anything)
    , (Pkg.json, C.anything)
    , (Pkg.html, C.anything)
    ]



-- GET INTERPRETER


getInterpreter :: Maybe String -> IO FilePath
getInterpreter maybeName =
  case maybeName of
    Just name ->
      getInterpreterHelp name (Dir.findExecutable name)

    Nothing ->
      getInterpreterHelp "node` or `nodejs" $
        do  exe1 <- Dir.findExecutable "node"
            exe2 <- Dir.findExecutable "nodejs"
            return (exe1 <|> exe2)


getInterpreterHelp :: String -> IO (Maybe FilePath) -> IO FilePath
getInterpreterHelp name findExe =
  do  maybePath <- findExe
      case maybePath of
        Just path ->
          return path

        Nothing ->
          do  IO.hPutStrLn IO.stderr (exeNotFound name)
              Exit.exitFailure


exeNotFound :: String -> String
exeNotFound name =
  "The REPL relies on node.js to execute JavaScript code outside the browser.\n"
  ++ "I could not find executable `" ++ name ++ "` on your PATH though!\n\n"
  ++ "You can install node.js from <http://nodejs.org/>. If it is already installed\n"
  ++ "but has a different name, use the --interpreter flag."
