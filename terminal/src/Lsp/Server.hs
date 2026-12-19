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

import qualified Lsp.Index as Index
import qualified Lsp.Indexer as Indexer
import qualified Lsp.Query as Query
import qualified Lsp.Rules as Rules
import qualified Lsp.Walk as Walk
import qualified Ficus.ElmStrict as ElmStrict
import qualified Parse.Module as Parse
import qualified Lsp.Transport as Transport
import qualified Make
import qualified NullDevice
import qualified Elm.Package as Pkg
import qualified File
import qualified Json.Encode as E_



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

              Rules.Answer ident ask uri line character ->
                do  value <- answer state ident ask uri line character
                    Transport.writeMessage value
                    return state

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
          do  (reports, indexes) <- runChild root existing
              found <- mapM (locate root trigger) reports
              let (published, notifications) = Rules.publish state root found
              mapM_ Transport.writeMessage notifications
              return (Rules.addIndexes published indexes)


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


runChild :: FilePath -> [FilePath] -> IO ([Rules.FileReport], [Index.Index])
runChild root files =
  do  exe <- Env.getExecutablePath
      directory <- Dir.getTemporaryDirectory
      (out, outHandle) <- IO.openBinaryTempFile directory "lsp-check.txt"
      let indexDir = out ++ ".idx.d"
      E.finally
        (do  -- the child's standard input and output are not the protocol's
             Dir.createDirectoryIfMissing True indexDir
             nothing <- IO.openBinaryFile NullDevice.path IO.ReadMode
             let process = (Proc.proc exe ("__lsp-check" : root : indexDir : files))
                             { Proc.std_in = Proc.UseHandle nothing
                             , Proc.std_out = Proc.UseHandle outHandle
                             , Proc.std_err = Proc.UseHandle outHandle
                             }
             code <- Proc.withCreateProcess process $ \_ _ _ handle_ -> Proc.waitForProcess handle_
             output <- BS.readFile out
             report <- Rules.parseReport output
             indexes <- readIndexes indexDir
             case (code, report) of
               (Exit.ExitSuccess, _) ->
                 return ([], indexes)

               (_, Just reports) ->
                 return (reports, indexes)

               (Exit.ExitFailure n, Nothing) ->
                 let how = if n < 0 then "was ended by signal " ++ show (negate n) else "ended with exit code " ++ show n
                 in return (Rules.crashReport how (BU.toString output), indexes))
        (do  IO.hClose outHandle
             Dir.removeFile out
             Dir.removeDirectoryRecursive indexDir)


-- | an index that cannot be read (a killed child) is skipped
readIndexes :: FilePath -> IO [Index.Index]
readIndexes dir =
  do  names <- Dir.listDirectory dir
      found <- mapM (\name -> File.readBytes Index.decoder (dir </> name)) names
      return [ index | Just index <- found ]



-- HOVER AND DEFINITION (L2)


answer :: Rules.State -> Rules.Id -> Rules.Ask -> [Char] -> Int -> Int -> IO E_.Value
answer state ident ask uri line character =
  case Rules.uriToPath uri of
    Nothing ->
      return (Rules.nullReply ident)

    Just path ->
      do  canonical <- E.try (Dir.canonicalizePath path)
          let key = either (\problem -> const path (problem :: E.IOException)) id canonical
          case Rules.indexOf state key of
            Nothing ->
              return (Rules.nullReply ident)

            Just index@(Index.Index own source defs _) ->
              case Query.spotAt index line character of
                Nothing ->
                  return (Rules.nullReply ident)

                Just spot ->
                  do  current <- readSource own
                      let stale = current /= source
                      case ask of
                        Rules.Hover ->
                          hover state ident index stale spot

                        Rules.Definition ->
                          definition state ident own source defs stale spot


hover :: Rules.State -> Rules.Id -> Index.Index -> Bool -> Index.Spot [Char] -> IO E_.Value
hover _ ident (Index.Index own source defs _) stale (Index.Spot range label tipe target) =
  do  doc <-
        case target of
          Index.There path name ->
            do  found <- defined path name own source defs
                return $
                  case found of
                    Just (Query.Place _ (Index.Range row _ _ _) text) -> Query.docComment text (lastPart name) row
                    Nothing -> Nothing

          _ ->
            return Nothing
      return (Rules.hoverReply ident (Query.hoverText stale label tipe doc) source range stale)


-- | the member's own name of `Type$$member`
lastPart :: [Char] -> [Char]
lastPart name =
  reverse (takeWhile (/= '$') (reverse name))


definition :: Rules.State -> Rules.Id -> FilePath -> [Char] -> [([Char], Index.Range)] -> Bool -> Index.Spot [Char] -> IO E_.Value
definition state ident own source defs stale (Index.Spot _ _ _ target) =
  case target of
    Index.Here range ->
      return (Rules.definitionReply ident own source range stale state)

    Index.There path name ->
      do  found <- defined path name own source defs
          return $
            case found of
              Just (Query.Place file range text) -> Rules.definitionReply ident file text range stale state
              Nothing -> Rules.nullReply ident

    Index.NoTarget ->
      return (Rules.nullReply ident)


-- | a definition by name: in the indexed module from its index, in another by parsing its source (no type check)
defined :: FilePath -> [Char] -> FilePath -> [Char] -> [([Char], Index.Range)] -> IO (Maybe Query.Place)
defined path name own source defs =
  if path == own
    then return (fmap (\range -> Query.Place own range source) (Query.definitionRange name defs))
    else
      do  text <- readSource path
          let fic = FP.takeExtension path == ".fic"
          let bytes = BU.fromString text
          -- a package module may use `port`, `effect` or kernel imports: each way of parsing is tried
          found <- parseAny fic bytes [ Parse.Application, Parse.Package Pkg.kernel, Parse.Package Pkg.dummyName ]
          return (fmap (\range -> Query.Place path range text) (Query.definitionRange name found))


parseAny :: Bool -> BS.ByteString -> [Parse.ProjectType] -> IO [([Char], Index.Range)]
parseAny fic bytes kinds =
  case kinds of
    [] -> return []
    kind : rest ->
      do  result <- ElmStrict.parse fic (ElmStrict.isElmModule fic) kind bytes
          case result of
            Right modul -> return (Walk.definitions modul)
            Left _ -> parseAny fic bytes rest



-- | `__lsp-check ROOT FILE...`
child :: [String] -> IO ()
child args =
  case args of
    root : indexDir : files@(_ : _) ->
      do  Dir.setCurrentDirectory root
          -- tests: wait, so that the test can kill this process
          fault <- Env.lookupEnv "FICUS_LSP_CHILD_WAIT"
          case fault of
            Just "1" -> waitForever
            _ -> return ()
          -- `make` ends the process with an exit code on a failure: the index is written first for what did check
          result <- E.try (Make.run files (Make.Flags False False (Just Make.DevNull) (Just Make.Json) Nothing False False Nothing Nothing Nothing Nothing False False))
          Indexer.write indexDir files
          case result of
            Right () -> return ()
            Left code -> E.throwIO (code :: Exit.ExitCode)

    _ ->
      do  IO.hPutStrLn IO.stderr "__lsp-check: this hidden command of lsp takes a project directory, a directory for indexes and source files"
          Exit.exitWith (Exit.ExitFailure 2)


waitForever :: IO ()
waitForever =
  Concurrent.threadDelay (600 * 1000 * 1000)
