-- T5-A5, cabal flag `sequential`: no threads. A fork is a DEFERRED action: it runs at its first `await` and keeps its result
-- or exception. It must not run at once: Build and Details fork first and fill the shared cell afterwards, so an action that
-- ran at the fork would find the cell empty. An action that nobody awaits never runs. Awaiting an action that is running
-- (a cycle of awaits) is a compiler bug: a crash with a message, where threads would wait for ever.
module ThreadSafe.Fork
  ( SafeMVar
  , await
  , cached
  --
  , fork_
  , fork
  , forkWithKey
  )
  where


import Control.Exception (SomeException, throwIO)
import Data.IORef (IORef, newIORef, readIORef, writeIORef)
import qualified Data.Map as Map

import qualified Crash
import ThreadSafe.Context (recrashWith)



-- SAFE MVAR


newtype SafeMVar a =
  SafeMVar (IORef (State a))


data State a
  = Deferred String (IO (Either SomeException a))
  | Running String
  | Done (Either SomeException a)


await :: SafeMVar a -> IO a
await (SafeMVar ref) =
  do  state <- readIORef ref
      case state of
        Done result ->
          finished result

        Deferred name work ->
          do  writeIORef ref (Running name)
              result <- work
              writeIORef ref (Done result)
              finished result

        Running name ->
          error ("compiler bug: awaited a deferred action that is already running (" ++ name ++ "): a cycle of awaits")


finished :: Either SomeException a -> IO a
finished result =
  case result of
    Right a -> return a
    Left  x -> throwIO x


cached :: a -> IO (SafeMVar a)
cached a =
  SafeMVar <$> newIORef (Done (Right a))



-- FORK


fork_ :: IO a -> IO (SafeMVar a)
fork_ work =
  SafeMVar <$> newIORef (Deferred "unnamed" (fmap Right work `Crash.recover` \x -> return (Left x)))


-- the context is added to what an internal error prints
fork :: [Char] -> IO a -> IO (SafeMVar a)
fork context work =
  SafeMVar <$> newIORef (Deferred context (fmap Right work `Crash.recover` \x -> return (Left (recrashWith context x))))


{-# INLINE forkWithKey #-}
forkWithKey :: (k -> [Char]) -> (k -> a -> IO b) -> Map.Map k a -> IO (Map.Map k (SafeMVar b))
forkWithKey toContext func dict =
  Map.traverseWithKey (\k v -> fork (toContext k) (func k v)) dict
