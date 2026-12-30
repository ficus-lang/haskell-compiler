{-# LANGUAGE OverloadedStrings #-}
module PageMain
  ( main
  )
  where

-- PG-SMALL (docs/notes/PG-SMALL.md): the main of the online playground's WASM compiler, in place of SelfMain's. It has one
-- command, `make FILE... --output=NAME.js`, which does what Make.run does for a JavaScript output and nothing else, so that
-- the C output (the specializer, its passes, CGen), native and WASM builds, and the other commands are not in the page's
-- module. Do not mention Make.run here: one mention brings all of it back. A change to the JavaScript path of Make.runFor,
-- runHelp or runLocked belongs here too. The Haskell compiler does not call this.

import qualified Data.NonEmptyList as NE
import qualified System.Environment as Env
import qualified Text.PrettyPrint.ANSI.Leijen as P

import qualified Build
import qualified Elm.Details as Details
import qualified Firmiana.CorePackages as CorePackages
import qualified Firmiana.Flags as Flags
import qualified Firmiana.Timings as Timings
import qualified Generate
import qualified GitCommands
import qualified Make
import qualified MakeRefusals as Refusals
import qualified Reporting
import qualified Reporting.Exit as Exit
import qualified Reporting.Task as Task
import qualified Root as R
import qualified Threads
import Terminal
import Terminal.Helpers


main :: IO ()
main =
  do  argStrings <- Env.getArgs
      app intro outro [ pageMake ] argStrings


intro :: P.Doc
intro =
  P.text "The compiler of the online playground."


outro :: P.Doc
outro =
  P.text "It has one command, make, and it makes JavaScript only."



-- COMMAND


data PageFlags =
  PageFlags
    { _debug :: Bool
    , _optimize :: Bool
    , _output :: Maybe Make.Output
    , _report :: Maybe Make.ReportType
    , _domRecover :: Maybe Bool
    }


pageMake :: Command
pageMake =
  let
    details =
      "The `make` command compiles Firmiana code to JavaScript."

    pageFlags =
      flags PageFlags
        |-- onOff "debug" "Turn on the time-travelling debugger."
        |-- onOff "optimize" "Turn on optimizations to make code smaller and faster."
        |-- flag "output" Make.output "The JavaScript file to write: NAME.js."
        |-- flag "report" Make.reportType "You can say --report=json to get error messages as JSON."
        |-- flag "dom-recover" Make.domRecoverParser "Firmiana: --dom-recover=on makes the virtual DOM survive DOM changes made outside it."
  in
  command "make" Uncommon details (P.text "") (zeroOrMore elmFile) pageFlags runPage



-- RUN


runPage :: [FilePath] -> PageFlags -> IO ()
runPage paths (PageFlags debug optimize maybeOutput report domRecover) =
  do  style <- Make.getStyle report
      maybeRoot <- R.findRoot
      Reporting.attemptWithStyle style Exit.makeToReport $
        case (maybeOutput, maybeRoot) of
          (Just (Make.JS target), Just root) -> runHelp root paths style target debug optimize domRecover
          (Just (Make.JS _), Nothing) -> return $ Left $ Exit.MakeNoOutline
          _ -> return $ Left $ Exit.MakeFirmiana [ "This compiler makes JavaScript only: give --output=NAME.js." ]


runHelp :: R.Root -> [FilePath] -> Reporting.Style -> FilePath -> Bool -> Bool -> Maybe Bool -> IO (Either Exit.Make ())
runHelp root paths style target debug optimize domRecover =
  do  setting <- CorePackages.readSetting (R.elm_json root)
      Flags.setCorePackages setting
      result <- runLocked root paths style target debug optimize domRecover
      Timings.report
      return result


runLocked :: R.Root -> [FilePath] -> Reporting.Style -> FilePath -> Bool -> Bool -> Maybe Bool -> IO (Either Exit.Make ())
runLocked root paths style target debug optimize domRecover =
  R.withRootLock root $ \writer stuff ->
  Task.run $
  do  desiredMode <- Make.getMode debug optimize
      Task.io Timings.start
      _ <- case paths of
             [] -> return []
             _ : _ -> Task.io (Make.writeJsOverlays root)
      Task.eio Exit.MakeGit (GitCommands.prepareMake root stuff False False)
      details <- Task.eio Exit.MakeBadDetails (Details.load writer style root stuff)
      case paths of
        [] ->
          do  exposed <- Make.getExposed details
              Make.buildExposed writer style root stuff details Nothing exposed

        p : ps ->
          do  artifacts <- Make.buildPaths writer style root stuff details (NE.List p ps)
              Task.io (Timings.lap "front end, wall (load, check, compile modules)" ())
              mapM_ (\problem -> Task.throw (Exit.MakeFirmiana [problem])) (Refusals.packageProgram details True (Make.getMains artifacts))
              case desiredMode of
                Make.Prod -> Task.mapError Exit.MakeBadGenerate (Generate.optimizeCheck stuff details artifacts)
                _ -> return ()
              case Make.getNoMains artifacts of
                [] ->
                  do  builder <- Make.toBuilder domRecover stuff details desiredMode artifacts
                      Make.generate writer style target builder (Build.getRootNames artifacts)
                      Task.io (Threads.noteJs style target)

                name : names ->
                  Task.throw (Exit.MakeNonMainFilesIntoJavaScript name names)
