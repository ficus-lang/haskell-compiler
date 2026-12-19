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
import Control.Monad (filterM)
import qualified Data.List as List
import qualified Data.Map.Strict as Map
import qualified Data.ByteString as BS
import qualified Data.ByteString.UTF8 as BU
import qualified System.Directory as Dir
import qualified System.Environment as Env
import qualified System.Exit as Exit
import System.FilePath ((</>))
import qualified System.FilePath as FP
import qualified System.IO as IO

import qualified Lsp.Checks as Checks
import qualified Lsp.Index as Index
import qualified Lsp.Indexer as Indexer
import qualified Lsp.Query as Query
import qualified Lsp.Rules as Rules
import qualified Lsp.Walk as Walk
import qualified Parse.Recover as Recover
import qualified Ficus.ElmStrict as ElmStrict
import qualified Parse.Module as Parse
import qualified Lsp.Transport as Transport
import qualified Make
import qualified Elm.Package as Pkg
import qualified Json.Encode as E_



-- THE SERVER


newtype Flags =
  Flags
    { _stdio :: Bool     -- editors pass --stdio; standard input and output is all there is
    }


-- | what the loop waits for: a message of the client, or the end of a check
data Event
  = Frame Transport.Frame
  | Checked FilePath Int FilePath [FilePath] Checks.Outcome     -- root, number, trigger, files


data Server =
  Server
    { _state :: Rules.State
    , _running :: Map.Map FilePath (Int, Checks.Running)        -- by root: the newest check
    , _count :: Int
    , _waiting :: [Rules.Id]                                    -- `ficus/sync` requests
    }


run :: () -> Flags -> IO ()
run () _ =
  do  Transport.setup
      events <- Concurrent.newChan
      _ <- Concurrent.forkIO (reader events)
      loop events (Server Rules.initial Map.empty 0 [])


reader :: Concurrent.Chan Event -> IO ()
reader events =
  do  result <- E.try Transport.readFrame
      case result of
        Left problem ->
          do  IO.hPutStrLn IO.stderr ("ficus lsp: " ++ show (problem :: E.SomeException))
              Concurrent.writeChan events (Frame Transport.End)

        Right frame ->
          do  Concurrent.writeChan events (Frame frame)
              case frame of
                Transport.End -> return ()
                _ -> reader events


loop :: Concurrent.Chan Event -> Server -> IO ()
loop events server =
  do  event <- Concurrent.readChan events
      -- one bad message or file must not end the server
      result <- E.try (handle events server event)
      case result of
        Right next ->
          loop events next

        Left problem ->
          case E.fromException problem of
            Just code ->
              E.throwIO (code :: Exit.ExitCode)

            Nothing ->
              do  let why = "ficus lsp: " ++ show (problem :: E.SomeException)
                  IO.hPutStrLn IO.stderr why
                  Transport.writeMessage (Rules.logMessage 1 why)
                  loop events server


handle :: Concurrent.Chan Event -> Server -> Event -> IO Server
handle events server event =
  case event of
    Frame Transport.End ->
      stop server (Exit.ExitFailure 1)

    Frame (Transport.BadFrame why) ->
      do  Transport.writeMessage (Rules.parseErrorReply why)
          return server

    Frame (Transport.Body bytes) ->
      do  parsed <- Rules.parseMessage bytes
          case parsed of
            Nothing ->
              do  Transport.writeMessage (Rules.parseErrorReply "a message that is not JSON-RPC")
                  return server

            Just message ->
              do  place <-
                    case message of
                      Rules.DidOpen uri _ -> findPlace uri
                      _ -> return Nothing
                  let (state, actions) = Rules.step (_state server) place message
                  perform events server { _state = state } actions

    Checked root number trigger files outcome ->
      case Map.lookup root (_running server) of
        Just (newest, _) | newest == number ->
          do  state <- finished (_state server) root trigger files outcome
              idle server { _state = state, _running = Map.delete root (_running server) }

        _ ->
          return server


-- | ends the children that run, then the server
stop :: Server -> Exit.ExitCode -> IO a
stop server code =
  do  let running = map snd (Map.elems (_running server))
      mapM_ Checks.cancel running
      mapM_ (Concurrent.readMVar . Checks._done) running
      Exit.exitWith code


-- | answers the waiting `ficus/sync` requests when no check runs
idle :: Server -> IO Server
idle server =
  if Map.null (_running server)
    then
      do  mapM_ (Transport.writeMessage . Rules.nullReply) (reverse (_waiting server))
          return server { _waiting = [] }
    else return server


perform :: Concurrent.Chan Event -> Server -> [Rules.Action] -> IO Server
perform events server actions =
  case actions of
    [] ->
      return server

    action : rest ->
      do  let state = _state server
          next <-
            case action of
              Rules.Send value ->
                do  Transport.writeMessage value
                    return server

              Rules.Stop clean ->
                stop server (if clean then Exit.ExitSuccess else Exit.ExitFailure 1)

              Rules.Symbols ident uri open ->
                do  let path = maybe "" id (Rules.uriToPath uri)
                    source <- maybe (readSource path) return open
                    parsed <- Rules.parseSymbols (FP.takeExtension path == ".fic") source
                    let (newState, value) = Rules.symbolsOf state ident uri parsed
                    Transport.writeMessage value
                    return server { _state = newState }

              Rules.Check root trigger files ->
                check events server root trigger files

              Rules.Answer ident ask uri line character ->
                do  value <- answer state ident ask uri line character
                    Transport.writeMessage value
                    return server

              Rules.CodeActions ident uri first final ->
                do  path <- canonicalize (maybe "" id (Rules.uriToPath uri))
                    disk <- readSource path
                    Transport.writeMessage (Rules.codeActionReply state ident uri path disk first final)
                    return server

              Rules.IfGone uri ->
                do  exists <- maybe (return True) Dir.doesFileExist (Rules.uriToPath uri)
                    if exists then return server else forgetFile server uri

              Rules.Forget uri ->
                do  exists <- maybe (return True) Dir.doesFileExist (Rules.uriToPath uri)
                    if exists then return server else forgetFile server uri

              Rules.WhenIdle ident ->
                idle server { _waiting = ident : _waiting server }

          perform events next rest


forgetFile :: Server -> [Char] -> IO Server
forgetFile server uri =
  do  let (state, notifications) = Rules.forget (_state server) uri
      mapM_ Transport.writeMessage notifications
      return server { _state = state }


canonicalize :: FilePath -> IO FilePath
canonicalize path =
  do  found <- E.try (Dir.canonicalizePath path)
      return (either (\problem -> const path (problem :: E.IOException)) id found)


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


-- | starts a check; the one of this project that still runs is cancelled
check :: Concurrent.Chan Event -> Server -> FilePath -> FilePath -> [FilePath] -> IO Server
check events server root trigger files =
  do  existing <- filterM Dir.doesFileExist files
      distinct <- fmap List.nub (mapM canonicalize existing)
      if null distinct
        then return server
        else
          do  let previous = fmap snd (Map.lookup root (_running server))
              case previous of
                Just running ->
                  do  Checks.cancel running
                      Transport.writeMessage (Rules.logMessage 3 ("ficus lsp: cancelled the older check of " ++ root))
                Nothing ->
                  return ()
              let number = _count server + 1
              running <- Checks.start previous root distinct (Rules.checkSeconds (_state server))
                           (Concurrent.writeChan events . Checked root number trigger distinct)
              return server { _running = Map.insert root (number, running) (_running server), _count = number }


finished :: Rules.State -> FilePath -> FilePath -> [FilePath] -> Checks.Outcome -> IO Rules.State
finished state root trigger files outcome =
  case outcome of
    Checks.Cancelled ->
      return state

    Checks.Finished reports recovered indexes ms failure ->
      do  made <- mapM (locate root trigger) reports
          -- L4: the problems of a file that was recovered replace those of `make`
          again <- mapM (locate root trigger) recovered
          let redone = [ path | (path, _, _) <- again ]
          let found = [ entry | entry@(path, _, _) <- made, notElem path redone ] ++ again
          mapM_ (\(Index.Index path _ _ _ _ partial) ->
                   if partial
                     then Transport.writeMessage (Rules.logMessage 3 ("ficus lsp: partial index of " ++ path))
                     else return ()) indexes
          let (published, notifications) = Rules.publish (Rules.addResults state files indexes) root found
          mapM_ Transport.writeMessage notifications
          case failure of
            Just how ->
              Transport.writeMessage (Rules.logMessage 1 ("ficus lsp: the check of " ++ root ++ " " ++ how))
            Nothing ->
              return ()
          Transport.writeMessage (Rules.logMessage 3
            ("ficus lsp: checked " ++ root ++ ": " ++ show (length files) ++ " file(s), " ++ show ms ++ " ms"))
          return published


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

            Just index@(Index.Index own source defs _ _ _) ->
              -- the position is one of the text the user has, which may differ from the indexed one; an edited line keeps its
              -- number, and the answer is marked stale
              let buffer = maybe source id (Rules.openText state uri) in
              case Query.spotAt index (maybe line id (Query.mapLine buffer source line)) character of
                Nothing ->
                  return (Rules.nullReply ident)

                Just spot ->
                  do  current <- readSource own
                      let stale = Rules.isStale state own source current
                      case ask of
                        Rules.Hover ->
                          hover state ident index buffer stale spot

                        Rules.Definition ->
                          definition state ident own source buffer defs (stale /= Nothing) spot


hover :: Rules.State -> Rules.Id -> Index.Index -> [Char] -> Maybe [Char] -> Index.Spot [Char] -> IO E_.Value
hover _ ident (Index.Index own source defs _ _ _) buffer stale (Index.Spot range label tipe target) =
  do  doc <-
        case target of
          Index.There path name ->
            do  found <- defined path name own source defs
                return $
                  case found of
                    Just (Query.Place _ _ row text) -> Query.docComment text (lastPart name) row
                    Nothing -> Nothing

          _ ->
            return Nothing
      let (text, found) = inBuffer source buffer range
      return (Rules.hoverReply ident (Query.hoverText stale label tipe doc) text found (stale /= Nothing))


-- | the member's own name of `Type$$member`
lastPart :: [Char] -> [Char]
lastPart name =
  reverse (takeWhile (/= '$') (reverse name))


-- | a range of the indexed text as one of the buffer; the indexed one where its lines were edited
inBuffer :: [Char] -> [Char] -> Index.Range -> ([Char], Index.Range)
inBuffer source buffer range =
  maybe (source, range) ((,) buffer) (Query.mapRange source buffer range)


definition :: Rules.State -> Rules.Id -> FilePath -> [Char] -> [Char] -> [([Char], (Index.Range, Int))] -> Bool -> Index.Spot [Char] -> IO E_.Value
definition state ident own source buffer defs stale (Index.Spot _ _ _ target) =
  case target of
    Index.Here range ->
      let (text, found) = inBuffer source buffer range in
      return (Rules.definitionReply ident own text found stale state)

    Index.There path name ->
      do  found <- defined path name own source defs
          return $
            case found of
              Just (Query.Place file range _ text) ->
                let (shown, moved) = if file == own then inBuffer source buffer range else (text, range) in
                Rules.definitionReply ident file shown moved stale state
              Nothing -> Rules.nullReply ident

    Index.NoTarget ->
      return (Rules.nullReply ident)


-- | a definition by name: in the indexed module from its index, in another by parsing its source (no type check)
defined :: FilePath -> [Char] -> FilePath -> [Char] -> [([Char], (Index.Range, Int))] -> IO (Maybe Query.Place)
defined path name own source defs =
  if path == own
    then return (fmap (\(range, row) -> Query.Place own range row source) (Query.definitionRange name defs))
    else
      do  text <- readSource path
          let fic = FP.takeExtension path == ".fic"
          let bytes = BU.fromString text
          -- a package module may use `port`, `effect` or kernel imports: each way of parsing is tried
          found <- parseAny fic bytes [ Parse.Application, Parse.Package Pkg.kernel, Parse.Package Pkg.dummyName ]
          return (fmap (\(range, row) -> Query.Place path range row text) (Query.definitionRange name found))


parseAny :: Bool -> BS.ByteString -> [Parse.ProjectType] -> IO [([Char], (Index.Range, Int))]
parseAny fic bytes kinds =
  case kinds of
    [] ->
      do  let parse = ElmStrict.parse fic (ElmStrict.isElmModule fic) Parse.Application
          salvaged <- Recover.salvage parse (BU.toString bytes)
          case salvaged of
            Just (_, Just (_, modul)) -> return (Walk.definitions modul)
            _ -> return []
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
          -- L4: the imports of a file that does not parse are built first, so that its good declarations can be checked
          needed <- Indexer.brokenImports files
          if null needed
            then return ()
            else
              do  built <- E.try (Make.run needed (Make.Flags False False (Just Make.DevNull) Nothing Nothing False False Nothing Nothing Nothing Nothing False False False))
                  case built of
                    Right () -> return ()
                    Left code -> const (return ()) (code :: Exit.ExitCode)
          -- `make` ends the process with an exit code on a failure: the index is written first for what did check
          result <- E.try (Make.run files (Make.Flags False False (Just Make.DevNull) (Just Make.Json) Nothing False False Nothing Nothing Nothing Nothing False False False))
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
