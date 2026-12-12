-- T5-A5: the progress output of a tracked phase (Reporting). The default build: the messages go through a Chan to a thread
-- that prints them; `lock` is held by that thread while it prints.
module ThreadSafe.Progress
  ( track
  , settle
  )
  where


import Control.Concurrent (forkIO)
import Control.Concurrent.Chan (Chan, newChan, readChan, writeChan)
import System.IO (hFlush, stdout)
import System.Timeout (timeout)

import qualified ThreadSafe.Cell as Cell



track
  :: Cell.Cell ()                        -- the lock of the terminal
  -> IO ()                              -- before the first message
  -> state
  -> (msg -> state -> IO state)         -- one message
  -> (state -> end -> IO ())            -- after the last one, with the result of the work
  -> ((msg -> IO ()) -> IO end)         -- the work, given the way to send a message
  -> IO end
track lock start initial step finish work =
  do  chan <- newChan

      _ <- forkIO $
        do  Cell.take lock
            start
            loop chan step finish initial
            Cell.put lock ()

      end <- work (writeChan chan . Left)
      writeChan chan (Right end)
      return end


loop :: Chan (Either msg end) -> (msg -> state -> IO state) -> (state -> end -> IO ()) -> state -> IO ()
loop chan step finish state =
  do  next <- readChan chan
      case next of
        Left msg -> loop chan step finish =<< step msg state
        Right end -> finish state end


-- wait for the progress output to end, before a report of an exception. Bounded: after an exception inside a tracked phase
-- nothing releases the lock
settle :: Cell.Cell () -> IO ()
settle lock =
  timeout 200000 (Cell.read lock) >> hFlush stdout
