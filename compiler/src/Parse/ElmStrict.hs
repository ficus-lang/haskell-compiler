{-# LANGUAGE MagicHash #-}
-- Ficus (fix/elm-strict): the Elm mode of the parser. A `.elm` module of a project (not an overlay module) is read as Elm
-- 0.19.3 reads it: every Ficus syntax extension (members and `derive` in a `where` block, constraint `where` blocks, `[a]`
-- list types, negative literal patterns, underscores in and binary number literals, names with a leading underscore, dotted
-- import aliases, the layout after a multi-line string) is switched off at its own place, so that the parser takes Elm's
-- path there and reports Elm's own error. `extern` is gated apart (Parse.Module, its `fic` flag).
--
-- The mode belongs to one parse. A module is parsed by one Haskell thread from start to end (the parser runs in IO), so the
-- mode is kept per thread: `withMode` marks the calling thread for the duration of the parse. This keeps the mode out of the
-- parser's State, which every primitive builds.
module Parse.ElmStrict
  ( withMode
  , isStrict
  , strict
  , ficusOnly
  )
  where


import Control.Concurrent (ThreadId, myThreadId)
import Control.Exception (bracket_)
import Data.IORef (IORef, newIORef, readIORef, atomicModifyIORef')
import qualified Data.Set as Set
import System.IO.Unsafe (unsafePerformIO)

import Parse.Primitives (Parser, Cursor)
import qualified Parse.Primitives as P



-- THE THREADS THAT PARSE IN THE ELM MODE


{-# NOINLINE strictThreads #-}
strictThreads :: IORef (Set.Set ThreadId)
strictThreads =
  unsafePerformIO (newIORef Set.empty)


-- | run a parse in the Elm mode (True) or the Ficus mode (False, the default)
withMode :: Bool -> IO a -> IO a
withMode elm action =
  if not elm then action else
  do  t <- myThreadId
      bracket_
        (atomicModifyIORef' strictThreads (\s -> (Set.insert t s, ())))
        (atomicModifyIORef' strictThreads (\s -> (Set.delete t s, ())))
        action


-- | is the current parse in the Elm mode?
isStrict :: IO Bool
isStrict =
  do  s <- readIORef strictThreads
      if Set.null s then return False else Set.member <$> myThreadId <*> pure s



-- PARSERS


-- | the mode, consuming nothing
strict :: Parser x Bool
strict =
  P.Parser $ \_ state _ eok _ _ ->
    do  s <- isStrict
        eok s state


-- | a Ficus-only alternative: in the Elm mode it fails without consuming anything, so a surrounding `oneOf` goes on as
-- Elm's would (and reports Elm's error when nothing else matches)
ficusOnly :: (Cursor -> x) -> Parser x a -> Parser x a
ficusOnly toError (P.Parser parser) =
  P.Parser $ \fpc state@(P.State _ _ _ cur) cok eok cerr eerr ->
    do  s <- isStrict
        if s then eerr cur toError else parser fpc state cok eok cerr eerr
