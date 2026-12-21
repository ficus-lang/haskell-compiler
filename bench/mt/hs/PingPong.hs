-- pingpong N: two threads pass a number to and fro through two MVars, N round trips. MT-MEASURE.
import Control.Concurrent
import Control.Monad
import GHC.Clock (getMonotonicTimeNSec)
import System.Environment (getArgs)

main :: IO ()
main = do
  [a] <- getArgs
  let n = read a :: Int
  t0 <- getMonotonicTimeNSec
  there <- newEmptyMVar
  back <- newEmptyMVar
  done <- newEmptyMVar
  _ <- forkIO $ let pong = do { k <- takeMVar there; when (k /= 0) (putMVar back k >> pong) } in pong
  _ <- forkIO $
    let ping :: Int -> Int -> IO ()
        ping 0 s = putMVar there 0 >> (putMVar done $! s)
        ping k s = do { putMVar there k; r <- takeMVar back; let { s' = s + r }; s' `seq` ping (k - 1) s' }
    in ping n 0
  s <- takeMVar done
  t1 <- getMonotonicTimeNSec
  print s
  putStrLn ("ms " ++ show (fromIntegral (t1 - t0) / 1e6 :: Double))
