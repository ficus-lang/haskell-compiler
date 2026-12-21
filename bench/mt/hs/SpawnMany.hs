-- spawnmany N: N threads (forkIO) that each add 1 to their number, in batches of 1000: a batch is
-- forked, then its MVars are taken in order. MT-MEASURE.
import Control.Concurrent
import Control.Monad
import GHC.Clock (getMonotonicTimeNSec)
import System.Environment (getArgs)

main :: IO ()
main = do
  [a] <- getArgs
  let n = read a :: Int
      batches :: Int -> Int -> IO Int
      batches from s
        | from >= n = return s
        | otherwise = do
            vs <- forM [from .. min n (from + 1000) - 1] $ \i -> do
              v <- newEmptyMVar
              _ <- forkIO (putMVar v $! i + 1)
              return v
            s' <- foldM (\acc v -> do { k <- takeMVar v; return $! acc + k }) s vs
            batches (from + 1000) s'
  t0 <- getMonotonicTimeNSec
  s <- batches 0 0
  t1 <- getMonotonicTimeNSec
  print s
  putStrLn ("ms " ++ show (fromIntegral (t1 - t0) / 1e6 :: Double))
