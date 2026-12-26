-- | ERR-7 (elm/compiler#2264): with --report=json, stderr holds one JSON value, so plain text notices are left out.
module Firmiana.JsonMode
  ( enable
  , enabled
  )
  where


import Data.IORef (IORef, newIORef, readIORef, writeIORef)
import System.IO.Unsafe (unsafePerformIO)


{-# NOINLINE flag #-}
flag :: IORef Bool
flag =
  unsafePerformIO (newIORef False)


enable :: IO ()
enable =
  writeIORef flag True


enabled :: IO Bool
enabled =
  readIORef flag
