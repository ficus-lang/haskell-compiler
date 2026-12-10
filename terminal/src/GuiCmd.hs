{-# LANGUAGE ForeignFunctionInterface, PatternGuards #-}
module GuiCmd
  ( Command(..)
  , parse
  , run
  )
  where


-- G1: `ficus gui run PAGE.html [ARGS]` and `ficus gui pack PAGE.html -o OUT [--id NAME]`, so that testers never call the
-- GUI host by name. Both replace this process (execv) with <bin>/../share/ficus/gui-host, so its output and exit status are
-- the command's own. Main takes `gui` before Terminal's parser: the arguments of `gui run` after the page are the host's.


import qualified Data.List as List
import Foreign.C.Error (throwErrno)
import Foreign.C.String (CString)
import Foreign.C.Types (CInt(..))
import Foreign.Marshal.Array (withArray0)
import Foreign.Marshal.Utils (withMany)
import Foreign.Ptr (Ptr, nullPtr)
import qualified GHC.Foreign
import GHC.IO.Encoding (getFileSystemEncoding)
import qualified System.Directory as Dir
import qualified System.Exit as Exit
import qualified System.FilePath as FP
import System.IO (hFlush, hPutStr, stderr, stdout)

import qualified GuiApp
import qualified Reporting.Exit as Report


data Command
  = Help
  | Run [String]                              -- the page and the host's other arguments
  | Pack FilePath FilePath (Maybe String)     -- page, output, --id
  | Bad String


-- | the arguments after `gui`
parse :: [String] -> Command
parse args =
  case args of
    [] -> Help
    [ "--help" ] -> Help
    "run" : rest@(first : _)
      | first == "--help" -> Help
      | otherwise -> Run rest
    [ "run" ] -> Bad "`ficus gui run` needs a page."
    "pack" : rest
      | elem "--help" rest -> Help
      | otherwise -> parsePack Nothing Nothing Nothing rest
    other : _ -> Bad ("There is no `ficus gui " ++ other ++ "` command.")


parsePack :: Maybe FilePath -> Maybe FilePath -> Maybe String -> [String] -> Command
parsePack page out ident args =
  case args of
    "-o" : value : rest | Nothing <- out -> parsePack page (Just value) ident rest
    "--id" : value : rest | Nothing <- ident -> parsePack page out (Just value) rest
    arg : rest
      | Just value <- List.stripPrefix "--id=" arg, Nothing <- ident -> parsePack page out (Just value) rest
      | take 1 arg /= "-", Nothing <- page -> parsePack (Just arg) out ident rest
      | otherwise -> Bad ("`ficus gui pack` cannot use the argument " ++ show arg ++ " here.")
    [] ->
      case (page, out) of
        (Just p, Just o) -> Pack p o ident
        (Nothing, _) -> Bad "`ficus gui pack` needs a page."
        (_, Nothing) -> Bad "`ficus gui pack` needs an output file: -o OUT"


usage :: String
usage =
  "Ficus: show a page in a desktop window, or pack it into a desktop app (Linux x86-64).\n\
  \\n\
  \    ficus gui run PAGE.html [--size WxH] [--id NAME]\n\
  \        Open a window on the page. Closing the window ends the command.\n\
  \\n\
  \    ficus gui pack PAGE.html -o OUT [--id NAME]\n\
  \        Write OUT, one executable with the GUI host and the page inside. The app id\n\
  \        names the app's stored data; the default comes from OUT.\n\
  \\n\
  \The page is what `ficus make src/Main.fic` writes without --output (index.html).\n"


run :: Command -> IO a
run command =
  case command of
    Help ->
      do  putStr usage
          Exit.exitSuccess

    Bad problem ->
      do  hPutStr stderr (problem ++ "\n\n" ++ usage)
          Exit.exitWith (Exit.ExitFailure 64)     -- the host's code for a bad command line

    Run args ->
      do  host <- findHost
          execHost host args

    Pack page out ident ->
      do  host <- findHost
          let name = maybe (GuiApp.outputId out Nothing) id ident
          if null name
            then fail_ (noIdProblem out)
            else execHost host [ "pack", page, "-o", out, "--id", name ]


findHost :: IO FilePath
findHost =
  do  host <- (FP.</> "gui-host") <$> GuiApp.shareDir
      there <- Dir.doesFileExist host
      if there then return host else fail_ (GuiApp.noHostProblem host)


fail_ :: String -> IO a
fail_ problem =
  do  Report.toStderr (Report.makeToReport (Report.MakeFicus [problem]))
      Exit.exitFailure


noIdProblem :: FilePath -> String
noIdProblem out =
  "@@ NO APP ID\n"
  ++ "The app id names the app's stored data. It is made of the ASCII letters and digits of the output name,\n"
  ++ "and " ++ show (FP.takeBaseName out) ++ " has none. Give one:\n"
  ++ "\n"
  ++ "    ficus gui pack page.html -o app --id myapp"



-- EXEC


foreign import ccall unsafe "unistd.h execv" c_execv :: CString -> Ptr CString -> IO CInt

foreign import ccall unsafe "signal.h signal" c_signal :: CInt -> Ptr () -> IO (Ptr ())


execHost :: FilePath -> [String] -> IO a
execHost host args =
  do  hFlush stdout
      encoding <- getFileSystemEncoding
      let withString = GHC.Foreign.withCString encoding
      withString host $ \path ->
        withMany withString (host : args) $ \argv ->
          withArray0 nullPtr argv $ \array ->
            do  _ <- c_signal 13 nullPtr     -- SIGPIPE back to its default: GHC ignores it, and exec would keep that
                _ <- c_execv path array
                throwErrno ("cannot run " ++ host)
