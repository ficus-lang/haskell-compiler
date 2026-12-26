{-# LANGUAGE BangPatterns #-}
-- T5-A5: the background writes of File.Writer. The default build: a thread per write; `withWrites` waits for all of them.
--
-- Firmiana: GHC lets one process open a file for writing only once at a time ("resource busy (file is locked)"), and
-- `Details.generate` starts the write of `d.dat` in a thread while the build may write it again. One lock per path,
-- taken in the order in which the writes are asked for, makes the two writes follow each other.
module ThreadSafe.Writes
  ( Writes
  , withWrites
  , write
  , writeBehind
  )
  where


import Control.Concurrent (forkFinally)
import Control.Concurrent.MVar (MVar, modifyMVar, newEmptyMVar, newMVar, putMVar, takeMVar)
import Control.Exception (SomeException, finally, throwIO)
import qualified Data.Map.Strict as Map
import System.IO.Unsafe (unsafePerformIO)



newtype Writes =
  Writes (MVar [MVar (Maybe SomeException)])


withWrites :: (Writes -> IO a) -> IO a
withWrites callback =
  do  workList <- newMVar []
      result <- callback (Writes workList)
      mvars <- takeMVar workList
      failures <- traverse takeMVar mvars
      -- Firmiana: a write that failed in its thread is raised here, after all the writes have ended
      case [ e | Just e <- reverse failures ] of
        e : _ -> throwIO e
        []    -> return result


write :: FilePath -> IO () -> IO ()
write path body =
  do  lock <- lockPath path
      body `finally` unlockPath lock


writeBehind :: Writes -> FilePath -> IO () -> IO ()
writeBehind (Writes workList) path body =
  do  mvar <- newEmptyMVar
      -- the lock of the path is taken here, before the write is forked: a later write of the same path
      -- (the final `d.dat` of a build after the one `Details.generate` started) waits for this one
      lock <- lockPath path
      -- Firmiana: the MVar is filled whatever the write does (forkFinally), with the exception if it failed;
      -- `withWrites` waits for it and raises the exception, instead of waiting for ever
      _ <- forkFinally (body `finally` unlockPath lock) (putMVar mvar . either Just (const Nothing))
      oldWork <- takeMVar workList
      let !newWork = mvar:oldWork
      putMVar workList newWork



-- PATH LOCKS


{-# NOINLINE pathLocks #-}
pathLocks :: MVar (Map.Map FilePath (MVar ()))
pathLocks =
  unsafePerformIO (newMVar Map.empty)


lockPath :: FilePath -> IO (MVar ())
lockPath path =
  do  lock <-
        modifyMVar pathLocks $ \locks ->
          case Map.lookup path locks of
            Just lock -> return (locks, lock)
            Nothing   -> do { lock <- newMVar () ; return (Map.insert path lock locks, lock) }
      takeMVar lock
      return lock


unlockPath :: MVar () -> IO ()
unlockPath lock =
  putMVar lock ()
