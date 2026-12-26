module ReplInput
  ( Reader
  , Line(..)
  , withReader
  , readLine
  , readLineWith
  , setCompletions
  , cancellable
  , childEval
  )
  where

-- WIN-D4b1: the line input of `repl`, out of Repl, which t5 translates. This is the Haskell compiler's (Haskeline: history file, arrow keys,
-- completion, prefilled text, Ctrl+C that drops a line); firmiana-tools/t5/kernel/Terminal/ReplInput.fmn is the translated compiler's twin
-- (plain lines). The Haskell compiler evaluates in its own process (`childEval`), the translated one in a child.
--
-- System.Console.Haskeline.IO runs an InputT action in a thread of its own and Haskeline's Ctrl+C handler (withInterrupt) is installed by the
-- action, so it is that thread that gets the Interrupt: a line is dropped as it was in the InputT loop. In an evaluation (no action running)
-- the RTS's UserInterrupt goes to the main thread: `cancellable`.

import Control.Exception (AsyncException(UserInterrupt), bracket, catch, throwIO)
import Data.IORef (IORef, newIORef, readIORef, writeIORef)
import qualified Data.List as List
import qualified System.Console.Haskeline as Repl
import qualified System.Console.Haskeline.IO as Input
import System.FilePath ((</>))

import qualified Root as R


data Reader =
  Reader
    { _input :: Input.InputState
    , _words :: IORef [(String, Bool)]
    }


data Line
  = Typed String
  | EndOfInput
  | Interrupted


-- | Does `repl` evaluate in a child process? Not in the Haskell compiler.
childEval :: Bool
childEval =
  False


withReader :: (Reader -> IO a) -> IO a
withReader body =
  do  cache <- R.getReplCache
      ref <- newIORef []
      let settings =
            Repl.Settings
              { Repl.historyFile = Just (cache </> "history")
              , Repl.autoAddHistory = True
              , Repl.complete = Repl.completeWord Nothing " \n" (\string -> fmap (matches string) (readIORef ref))
              }
      bracket (Input.initializeInput settings) Input.closeInput $ \input ->
        body (Reader input ref)


-- | The words that the Tab key completes: each with whether it is the end of what is typed (an import is, a name is not), in the order of the list.
setCompletions :: Reader -> [(String, Bool)] -> IO ()
setCompletions (Reader _ ref) =
  writeIORef ref


matches :: String -> [(String, Bool)] -> [Repl.Completion]
matches string =
  foldr add []
  where
    add (suggestion, isFinished) completions =
      if List.isPrefixOf string suggestion
      then Repl.Completion suggestion suggestion isFinished : completions
      else completions


readLine :: Reader -> String -> IO Line
readLine reader prompt =
  query reader (Repl.getInputLine prompt)


-- | The text is in the line already (a Tab key and the arrow keys edit it)
readLineWith :: Reader -> String -> String -> IO Line
readLineWith reader prompt initial =
  query reader (Repl.getInputLineWithInitial prompt (initial, ""))


query :: Reader -> Repl.InputT IO (Maybe String) -> IO Line
query (Reader input _) action =
  Input.queryInput input $
    Repl.withInterrupt $
      Repl.handleInterrupt (return Interrupted) $
        fmap toLine action


toLine :: Maybe String -> Line
toLine maybeLine =
  case maybeLine of
    Nothing -> EndOfInput
    Just chars -> Typed chars


-- | `cancellable handler action`: Ctrl+C in the action runs the handler instead
cancellable :: IO a -> IO a -> IO a
cancellable onCancel action =
  catch action $ \exception ->
    case exception of
      UserInterrupt -> onCancel
      _ -> throwIO exception
