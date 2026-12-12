-- T5-A5, cabal flag `sequential`: each write is done at once, so no lock per path is needed. A failure of a background write
-- is kept and raised at the end of `withWrites`, the first one asked for, as in the default build (and T5-K2's Builder.File).
module ThreadSafe.Writes
  ( Writes
  , withWrites
  , write
  , writeBehind
  )
  where


import Control.Exception (SomeAsyncException, SomeException, fromException, throwIO, try)
import Data.IORef (IORef, newIORef, readIORef, modifyIORef')



newtype Writes =
  Writes (IORef (Maybe SomeException))


withWrites :: (Writes -> IO a) -> IO a
withWrites callback =
  do  ref <- newIORef Nothing
      result <- callback (Writes ref)
      failure <- readIORef ref
      case failure of
        Just e -> throwIO e
        Nothing -> return result


write :: FilePath -> IO () -> IO ()
write _ body =
  body


writeBehind :: Writes -> FilePath -> IO () -> IO ()
writeBehind (Writes ref) _ body =
  do  outcome <- try body
      case outcome of
        Right () ->
          return ()

        Left e ->
          case fromException e :: Maybe SomeAsyncException of
            Just _ -> throwIO e      -- an interrupt is not a failed write
            Nothing -> modifyIORef' ref (maybe (Just e) Just)
