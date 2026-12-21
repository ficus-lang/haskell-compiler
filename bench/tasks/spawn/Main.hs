-- BENCH-MT task (b), Haskell: N threads that do nothing but signal their own MVar, then wait for all.
-- Prints `spawn count=N done=D`. ghc -O2 -threaded -rtsopts -j1 Main.hs; run with +RTS -M6g -N<n>
import Control.Concurrent
import Control.Monad (foldM, replicateM)
import System.Environment (getArgs)

main :: IO ()
main = do
  args <- getArgs
  let n = case args of (a : _) -> read a; _ -> 1000
  result <- newEmptyMVar
  _ <- forkIO $ do
    ends <- replicateM n (do m <- newEmptyMVar; _ <- forkIO (putMVar m ()); return m)
    done <- foldM (\c m -> takeMVar m >> (return $! c + 1)) (0 :: Int) ends
    putMVar result done
  done <- takeMVar result
  putStrLn ("spawn count=" ++ show n ++ " done=" ++ show done)
