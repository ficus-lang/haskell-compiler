-- The default build: a fork is a thread. See src/sequential/ThreadSafe/Fork.hs for the other one (cabal flag `sequential`).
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


import Control.Concurrent (forkIO)
import Control.Concurrent.MVar (MVar, newEmptyMVar, newMVar, putMVar, readMVar)
import Control.Exception (SomeException, throwIO)
import qualified Data.Map as Map

import qualified Crash
import ThreadSafe.Context (recrashWith)



-- SAFE MVAR


newtype SafeMVar a =
  SafeMVar (MVar (Either SomeException a))


await :: SafeMVar a -> IO a
await (SafeMVar mvar) =
  do  result <- readMVar mvar
      case result of
        Right a -> return a
        Left  x -> throwIO x


cached :: a -> IO (SafeMVar a)
cached a =
  SafeMVar <$> newMVar (Right a)



-- FORK


fork_ :: IO a -> IO (SafeMVar a)
fork_ work =
  do  mvar <- newEmptyMVar
      _ <- forkIO $ putMVar mvar =<< (fmap Right work `Crash.recover` \x -> return (Left x))
      return (SafeMVar mvar)


-- the context is added to what an internal error prints
fork :: [Char] -> IO a -> IO (SafeMVar a)
fork context work =
  do  mvar <- newEmptyMVar
      _ <- forkIO $ putMVar mvar =<< (fmap Right work `Crash.recover` \x -> return (Left (recrashWith context x)))
      return (SafeMVar mvar)


{-# INLINE forkWithKey #-}
forkWithKey :: (k -> [Char]) -> (k -> a -> IO b) -> Map.Map k a -> IO (Map.Map k (SafeMVar b))
forkWithKey toContext func dict =
  Map.traverseWithKey (\k v -> fork (toContext k) (func k v)) dict
