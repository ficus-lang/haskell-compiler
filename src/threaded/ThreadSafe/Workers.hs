-- CS-7 (docs/notes/CS-7.md): one function over a long list, by several threads. See src/sequential/ThreadSafe/Workers.hs for the other
-- version (cabal flag `sequential`; the self-hosted compiler), which is a plain call.
module ThreadSafe.Workers
  ( mapParts
  )
  where


import Control.Concurrent (forkIO, getNumCapabilities)
import Control.Concurrent.MVar (MVar, newEmptyMVar, putMVar, readMVar)
import Control.Exception (SomeException, evaluate, throwIO, try)
import Control.Monad (replicateM_, void)
import Data.Char (isDigit)
import Data.IORef (IORef, atomicModifyIORef', newIORef, writeIORef)
import System.Environment (lookupEnv)



-- | `mapParts whole f xs`: the list cut into parts, `f` of each part, in the order of the list. How many parts there are depends on the
-- number of workers, so the caller must join the results in a way that gives the same for every cut. `whole` evaluates a result: the
-- workers do all of the work, and nothing of it is left to the caller.
--
-- A part that fails ends the call with its exception; of several, the first in the list, as in a loop.
--
-- FIRMIANA_WORKERS=N: N workers (default: the processors, at most 8). FIRMIANA_WORKERS=Nr, a test: N as above, but each part starts when
-- the one after it has ended.
mapParts :: (b -> ()) -> ([a] -> b) -> [a] -> IO [b]
mapParts whole f xs =
  do  (workers, backwards) <- setting
      let parts = cut workers xs
          run part = evaluate (let r = f part in whole r `seq` r)
      case parts of
        _ | workers <= 1 || null (drop 1 parts) ->
          mapM run parts

        _ ->
          do  cells <- mapM (\part -> (,) part <$> newEmptyMVar) parts
              if backwards
                then mapM_ forkIO (zipWith (after run) cells (map (Just . snd) (drop 1 cells) ++ [Nothing]))
                else
                  do  queue <- newIORef cells
                      replicateM_ (min workers (length parts)) (forkIO (work run queue))
              mapM (\(_, cell) -> readMVar cell >>= either throwIO return) cells


type Cell b = MVar (Either SomeException b)


-- the parts are taken in order: when one fails, all before it have been taken, and none after it is needed
work :: ([a] -> IO b) -> IORef [([a], Cell b)] -> IO ()
work run queue =
  do  next <- atomicModifyIORef' queue (\q -> case q of { [] -> ([], Nothing); job : rest -> (rest, Just job) })
      case next of
        Nothing -> return ()
        Just (part, cell) ->
          do  result <- try (run part)
              putMVar cell result
              case result of
                Left _ -> writeIORef queue []
                Right _ -> work run queue


after :: ([a] -> IO b) -> ([a], Cell b) -> Maybe (Cell b) -> IO ()
after run (part, cell) later =
  do  maybe (return ()) (void . readMVar) later
      try (run part) >>= putMVar cell


setting :: IO (Int, Bool)
setting =
  do  value <- lookupEnv "FIRMIANA_WORKERS"
      processors <- getNumCapabilities
      return $
        case fmap (span isDigit) value of
          Just (digits@(_ : _), rest) | length digits < 4 && rest `elem` ["", "r"] -> (max 1 (read digits), rest == "r")
          _ -> (min 8 processors, False)


-- parts of equal length, about 8 for each worker, of at least 8 items
cut :: Int -> [a] -> [[a]]
cut workers xs =
  if null xs then [] else if workers <= 1 then [xs] else go xs
  where
    size = max 8 (length xs `div` (8 * workers) + 1)
    go ys = case splitAt size ys of
              (part, []) -> [part]
              (part, rest) -> part : go rest
