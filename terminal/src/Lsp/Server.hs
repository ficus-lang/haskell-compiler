module Lsp.Server
  ( Flags(..)
  , run
  , child
  )
  where

-- L1 (docs/notes/LSP-D.md): `ficus lsp`. Lsp.Rules decides, Lsp.Transport frames; here are the files and the child. A project is
-- checked in a child of this program (the hidden command `__lsp-check ROOT FILE...`), as `make --report=json --output=/dev/null`
-- checks it: a crash of the compiler costs one check, not the server.

import qualified Control.Concurrent as Concurrent
import qualified Control.Exception as E
import qualified Data.ByteString as BS
import qualified Data.ByteString.UTF8 as BU
import qualified System.Directory as Dir
import qualified System.Environment as Env
import qualified System.Exit as Exit
import System.FilePath ((</>))
import qualified System.FilePath as FP
import qualified System.IO as IO
import qualified System.Process as Proc

import qualified Lsp.Rules as Rules
import qualified Lsp.Transport as Transport
import qualified Make
import qualified NullDevice



-- THE SERVER


newtype Flags =
  Flags
    { _stdio :: Bool     -- editors pass --stdio; standard input and output is all there is
    }


run :: () -> Flags -> IO ()
run () _ =
  do  Transport.setup
      loop Rules.initial


loop :: Rules.State -> IO ()
loop state =
  do  frame <- Transport.readFrame
      case frame of
        Transport.End ->
          Exit.exitWith (Exit.ExitFailure 1)

        Transport.BadFrame why ->
          do  Transport.writeMessage (Rules.parseErrorReply why)
              loop state

        Transport.Body bytes ->
          do  parsed <- Rules.parseMessage bytes
              case parsed of
                Nothing ->
                  do  Transport.writeMessage (Rules.parseErrorReply "a message that is not JSON-RPC")
                      loop state

                Just message ->
                  do  -- one bad message or file must not end the server
                      result <- E.try (handle state message)
                      case result of
                        Right newState ->
                          loop newState

                        Left problem ->
                          case E.fromException problem of
                            Just code ->
                              E.throwIO (code :: Exit.ExitCode)

                            Nothing ->
                              do  IO.hPutStrLn IO.stderr ("ficus lsp: " ++ show (problem :: E.SomeException))
                                  loop state


handle :: Rules.State -> Rules.Message -> IO Rules.State
handle state message =
  do  place <-
        case message of
          Rules.DidOpen uri _ -> findPlace uri
          _ -> return Nothing
      let (newState, actions) = Rules.step state place message
      perform newState actions


perform :: Rules.State -> [Rules.Action] -> IO Rules.State
perform state actions =
  case actions of
    [] ->
      return state

    action : rest ->
      do  newState <-
            case action of
              Rules.Send value ->
                do  Transport.writeMessage value
                    return state

              Rules.Stop clean ->
                Exit.exitWith (if clean then Exit.ExitSuccess else Exit.ExitFailure 1)

              Rules.Symbols ident uri open ->
                do  let path = maybe "" id (Rules.uriToPath uri)
                    source <- maybe (readSource path) return open
                    value <- Rules.symbolsReply ident (FP.takeExtension path == ".fic") source
                    Transport.writeMessage value
                    return state

              Rules.Check root trigger files ->
                check state root trigger files

          perform newState rest


-- | the file of a document: a source file that exists, below a directory with elm.json or ficus.json
findPlace :: [Char] -> IO (Maybe Rules.Place)
findPlace uri =
  case Rules.uriToPath uri of
    Just path | Rules.isSourcePath path ->
      do  exists <- Dir.doesFileExist path
          if not exists
            then return Nothing
            else
              do  canonical <- Dir.canonicalizePath path
                  root <- findRoot (FP.takeDirectory canonical)
                  return (fmap (Rules.Place canonical) root)

    _ ->
      return Nothing


findRoot :: FilePath -> IO (Maybe FilePath)
findRoot dir =
  do  elm <- Dir.doesFileExist (dir </> "elm.json")
      fic <- Dir.doesFileExist (dir </> "ficus.json")
      let parent = FP.takeDirectory dir
      if elm || fic
        then return (Just dir)
        else if parent == dir then return Nothing else findRoot parent


-- | the text of a file, or nothing when it cannot be read
readSource :: FilePath -> IO [Char]
readSource path =
  do  result <- E.try (BS.readFile path)
      case result of
        Left problem -> const (return "") (problem :: E.IOException)
        Right bytes -> return (BU.toString bytes)



-- CHECK


check :: Rules.State -> FilePath -> FilePath -> [FilePath] -> IO Rules.State
check state root trigger files =
  do  existing <- filterM' Dir.doesFileExist files
      if null existing
        then return state
        else
          do  reports <- runChild root existing
              found <- mapM (locate root trigger) reports
              let (newState, notifications) = Rules.publish state root found
              mapM_ Transport.writeMessage notifications
              return newState


filterM' :: (a -> IO Bool) -> [a] -> IO [a]
filterM' keep list =
  case list of
    [] -> return []
    x : xs ->
      do  kept <- keep x
          others <- filterM' keep xs
          return (if kept then x : others else others)


-- | a problem of no file is the problem of the file that was saved
locate :: FilePath -> FilePath -> Rules.FileReport -> IO (FilePath, [Char], [Rules.Problem])
locate root trigger (Rules.FileReport maybePath problems) =
  do  path <-
        case maybePath of
          Nothing ->
            return trigger

          Just given ->
            do  let full = if FP.isAbsolute given then given else root </> given
                exists <- Dir.doesFileExist full
                if exists then Dir.canonicalizePath full else return trigger
      source <- readSource path
      return (path, source, problems)


runChild :: FilePath -> [FilePath] -> IO [Rules.FileReport]
runChild root files =
  do  exe <- Env.getExecutablePath
      directory <- Dir.getTemporaryDirectory
      (out, outHandle) <- IO.openBinaryTempFile directory "lsp-check.txt"
      E.finally
        (do  -- the child's standard input and output are not the protocol's
             nothing <- IO.openBinaryFile NullDevice.path IO.ReadMode
             let process = (Proc.proc exe ("__lsp-check" : root : files))
                             { Proc.std_in = Proc.UseHandle nothing
                             , Proc.std_out = Proc.UseHandle outHandle
                             , Proc.std_err = Proc.UseHandle outHandle
                             }
             code <- Proc.withCreateProcess process $ \_ _ _ handle_ -> Proc.waitForProcess handle_
             output <- BS.readFile out
             report <- Rules.parseReport output
             case (code, report) of
               (Exit.ExitSuccess, _) ->
                 return []

               (_, Just reports) ->
                 return reports

               (Exit.ExitFailure n, Nothing) ->
                 let how = if n < 0 then "was ended by signal " ++ show (negate n) else "ended with exit code " ++ show n
                 in return (Rules.crashReport how (BU.toString output)))
        (do  IO.hClose outHandle
             Dir.removeFile out)


-- | `__lsp-check ROOT FILE...`
child :: [String] -> IO ()
child args =
  case args of
    root : files@(_ : _) ->
      do  Dir.setCurrentDirectory root
          -- tests: wait, so that the test can kill this process
          fault <- Env.lookupEnv "FICUS_LSP_CHILD_WAIT"
          case fault of
            Just "1" -> waitForever
            _ -> return ()
          Make.run files (Make.Flags False False (Just Make.DevNull) (Just Make.Json) Nothing False False Nothing Nothing Nothing Nothing)

    _ ->
      do  IO.hPutStrLn IO.stderr "__lsp-check: this hidden command of lsp takes a project directory and source files"
          Exit.exitWith (Exit.ExitFailure 2)


waitForever :: IO ()
waitForever =
  Concurrent.threadDelay (600 * 1000 * 1000)
