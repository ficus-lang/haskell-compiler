{-# LANGUAGE OverloadedStrings, QuasiQuotes #-}
module Develop
  ( Flags(..)
  , run
  , child
  )
  where

-- WIN-D4b3 (docs/notes/WIN-D4B.md): `reactor` in both compilers. Develop.Rules decides every answer, Develop.Serve is the server (Snap in
-- the Haskell compiler; Kernel.Serve in the self-hosted one, firmiana-tools/t5/kernel/Terminal/Develop/Serve.fmn). The default address is
-- localhost (127.0.0.1 and ::1), and then a request must name it (421 against DNS rebinding); --host gives another one. The self-hosted
-- compiler compiles each page in a child process of its own executable (`child`, the hidden command `__reactor-page`): a crash of the
-- compiler is a page with status 500, and the server goes on.

import qualified Control.Exception as E
import qualified Data.ByteString as BS
import qualified Data.ByteString.Builder as B
import qualified Data.NonEmptyList as NE
import qualified System.Directory as Dir
import qualified System.Environment as Env
import qualified System.Exit as Exit
import qualified System.Info as Info
import qualified System.IO as IO
import qualified System.Process as Proc

import qualified String as S

import qualified AST.Prim.Module as Module
import qualified Build
import qualified Elm.Details as Details
import qualified Develop.Generate.Help as Help
import qualified Develop.Rules as Rules
import qualified Develop.Serve as Serve
import qualified Generate.Html as Html
import qualified Generate
import qualified Reporting
import qualified Reporting.Exit as Exit
import qualified Reporting.Task as Task
import qualified Root as R



-- RUN THE DEV SERVER


data Flags =
  Flags
    { _port :: Maybe Int
    , _host :: Maybe String
    }


run :: () -> Flags -> IO ()
run () (Flags maybePort maybeHost) =
  do  let port = maybe 8000 id maybePort
      let host = maybe "localhost" id maybeHost
      if not (Rules.validAddress host)
        then
          do  IO.hPutStrLn IO.stderr $
                "The address " ++ show host ++ " is not one that reactor takes. Give localhost (the default: 127.0.0.1 and ::1, only this\
                \ computer), or an IP address, such as --host=127.0.0.1, --host=::1 or --host=0.0.0.0 (every address of this computer)."
              Exit.exitWith (Exit.ExitFailure 1)
        else
          do  if Serve.childPages then keepHomeForChildren else return ()
              failure <- Serve.serve host port (ready host) (Rules.answer (Info.os == "mingw32") (Rules.isLoopback host) compilePage)
              case failure of
                Serve.PortInUse ->
                  IO.hPutStrLn IO.stderr $
                    "The port " ++ show port ++ " is in use on " ++ host ++ ": another program, perhaps another reactor, listens there.\
                    \ Give another port, for example: --port=" ++ show (port + 1)

                Serve.Unavailable why ->
                  IO.hPutStrLn IO.stderr $
                    "The reactor cannot listen on " ++ host ++ ", port " ++ show port ++ ": " ++ why
              Exit.exitWith (Exit.ExitFailure 1)


ready :: String -> Int -> IO ()
ready host port =
  do  let shown = if elem ':' host then "[" ++ host ++ "]" else host
      putStrLn $ "Go to http://" ++ shown ++ ":" ++ show port ++ " to see your project dashboard."
      IO.hFlush IO.stdout


-- | ELM_HOME alone makes each process say that it is deprecated (on a terminal; Root.warnElmHome, once per process): a child of ours would
-- say it for every page. The home is FIRMIANA_HOME for the children, which is the same folder. (As ReplEval's.)
keepHomeForChildren :: IO ()
keepHomeForChildren =
  do  firmianaHome <- Env.lookupEnv "FIRMIANA_HOME"
      elmHome <- Env.lookupEnv "ELM_HOME"
      case (firmianaHome, elmHome) of
        (Nothing, Just home@(_:_)) -> Env.setEnv "FIRMIANA_HOME" home
        (Just "", Just home@(_:_)) -> Env.setEnv "FIRMIANA_HOME" home
        _ -> return ()



-- PAGES


compilePage :: FilePath -> IO Serve.Response
compilePage path =
  if Serve.childPages
    then inChild path
    else Rules.sourcePage <$> pageOf path


-- | The program, or the page of its errors (status 200, as Elm's).
pageOf :: FilePath -> IO B.Builder
pageOf path =
  do  result <- compile path
      case result of
        Right builder ->
          return builder

        Left exit ->
          return $ Help.makePageHtml (Module.fromString [S.ascii|Errors|]) $ Just $
            Exit.toJson $ Exit.reactorToReport exit


compile :: FilePath -> IO (Either Exit.Reactor B.Builder)
compile path =
  do  maybeRoot <- R.findRoot
      case maybeRoot of
        Nothing ->
          return $ Left $ Exit.ReactorNoOutline

        Just root ->
          R.withRootLock root $ \writer stuff ->
          Task.run $
            do  details <- Task.eio Exit.ReactorBadDetails $ Details.load writer Reporting.silent root stuff
                artifacts <- Task.eio Exit.ReactorBadBuild $ Build.fromPaths writer Reporting.silent root stuff details (NE.List path [])
                javascript <- Task.mapError Exit.ReactorBadGenerate $ Generate.dev Nothing stuff details artifacts
                let (NE.List name _) = Build.getRootNames artifacts
                return $ Html.sandwich name javascript



-- CHILD PROCESS


-- | The page in a child of this program: it writes the page to a file of its own and ends with 0; anything else (a crash, a signal) is a
-- page with status 500. The path is an argument after the hidden command, never a flag, also when it begins with `-`.
inChild :: FilePath -> IO Serve.Response
inChild path =
  do  exe <- Env.getExecutablePath
      directory <- Dir.getTemporaryDirectory
      (out, handle) <- IO.openBinaryTempFile directory "reactor-page.html"
      IO.hClose handle
      E.finally
        (do  code <- Proc.withCreateProcess (Proc.proc exe ["__reactor-page", path, out]) $ \_ _ _ process ->
               Proc.waitForProcess process
             case code of
               Exit.ExitSuccess ->
                 do  bytes <- BS.readFile out
                     return (Rules.sourcePage (B.byteString bytes))

               Exit.ExitFailure n ->
                 return (Rules.crashPage path n))
        (Dir.removeFile out)


-- | `__reactor-page PATH OUT`: the page of PATH into the file OUT.
child :: [String] -> IO ()
child args =
  case args of
    [path, out] ->
      do  builder <- pageOf path
          B.writeFile out builder

    _ ->
      do  IO.hPutStrLn IO.stderr "__reactor-page: this hidden command of reactor takes a source file and an output file"
          Exit.exitWith (Exit.ExitFailure 2)
