-- T5-A5, cabal flag `sequential`: a cell is an IORef. Nothing else runs that could fill an empty cell or empty a full one,
-- so where an MVar would block, the compiler has a bug: crash with a message.
module ThreadSafe.Cell
  ( Cell
  , new
  , newEmpty
  , read
  , take
  , put
  )
  where


import Prelude hiding (read, take)
import Data.IORef (IORef, newIORef, readIORef, writeIORef)



newtype Cell a =
  Cell (IORef (Maybe a))


new :: a -> IO (Cell a)
new a =
  Cell <$> newIORef (Just a)


newEmpty :: IO (Cell a)
newEmpty =
  Cell <$> newIORef Nothing


read :: Cell a -> IO a
read (Cell ref) =
  maybe (error "compiler bug: read of an empty cell (sequential build)") return =<< readIORef ref


take :: Cell a -> IO a
take (Cell ref) =
  do  content <- readIORef ref
      case content of
        Just a ->
          do  writeIORef ref Nothing
              return a

        Nothing ->
          error "compiler bug: take from an empty cell (sequential build)"


put :: Cell a -> a -> IO ()
put (Cell ref) a =
  do  content <- readIORef ref
      case content of
        Nothing -> writeIORef ref (Just a)
        Just _ -> error "compiler bug: put into a full cell (sequential build)"
