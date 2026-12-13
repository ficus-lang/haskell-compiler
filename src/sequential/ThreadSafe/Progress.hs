-- T5-A5, cabal flag `sequential`: a message is printed when it is sent; no Chan, thread or time limit. As in the default
-- build, the last line is not printed when the work ends with an exception.
module ThreadSafe.Progress
  ( track
  , settle
  )
  where


import Data.IORef (newIORef, readIORef, writeIORef)
import System.IO (hFlush, stdout)

import qualified ThreadSafe.Cell as Cell



track
  :: Cell.Cell ()                        -- the lock of the terminal: not needed here
  -> IO ()                              -- before the first message
  -> state
  -> (msg -> state -> IO state)         -- one message
  -> (state -> end -> IO ())            -- after the last one, with the result of the work
  -> ((msg -> IO ()) -> IO end)         -- the work, given the way to send a message
  -> IO end
track _ start initial step finish work =
  do  start
      ref <- newIORef initial
      end <- work (\msg -> readIORef ref >>= step msg >>= writeIORef ref)
      state <- readIORef ref
      finish state end
      return end


settle :: Cell.Cell () -> IO ()
settle _ =
  hFlush stdout
