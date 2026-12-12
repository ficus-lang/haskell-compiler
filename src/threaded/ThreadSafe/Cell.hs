-- T5-A5: the shared mutable cells of the builder that are not forks. The default build: an MVar.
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
import Control.Concurrent.MVar (MVar, newEmptyMVar, newMVar, putMVar, readMVar, takeMVar)



newtype Cell a =
  Cell (MVar a)


{-# INLINE new #-}
new :: a -> IO (Cell a)
new a =
  Cell <$> newMVar a


{-# INLINE newEmpty #-}
newEmpty :: IO (Cell a)
newEmpty =
  Cell <$> newEmptyMVar


{-# INLINE read #-}
read :: Cell a -> IO a
read (Cell m) =
  readMVar m


{-# INLINE take #-}
take :: Cell a -> IO a
take (Cell m) =
  takeMVar m


{-# INLINE put #-}
put :: Cell a -> a -> IO ()
put (Cell m) =
  putMVar m
