{-# LANGUAGE BangPatterns #-}
-- BENCH-MT task (a), Haskell: the same two processes with forkIO and MVar. Prints `pingpong rounds=N sum=S`.
-- ghc -O2 -threaded -rtsopts -j1 Main.hs; run with +RTS -M6g -N<n>
import Control.Concurrent
import System.Environment (getArgs)

data Ping = Ping !Int (MVar Int)

ponger :: Int -> MVar Ping -> IO ()
ponger 0 _ = return ()
ponger n inbox = do
  Ping k reply <- takeMVar inbox
  putMVar reply (k + 1)
  ponger (n - 1) inbox

pinger :: Int -> Int -> MVar Ping -> Int -> MVar Int -> IO Int
pinger !i n to !acc box
  | i == n = return acc
  | otherwise = do
      putMVar to (Ping i box)
      k <- takeMVar box
      pinger (i + 1) n to (acc + k) box

main :: IO ()
main = do
  args <- getArgs
  let n = case args of (a : _) -> read a; _ -> 1000
  result <- newEmptyMVar
  -- the driver is a lightweight thread too (the main thread is bound to an OS thread)
  _ <- forkIO $ do
    inbox <- newEmptyMVar
    box <- newEmptyMVar
    served <- newEmptyMVar
    _ <- forkIO (ponger n inbox >> putMVar served ())
    answer <- newEmptyMVar
    _ <- forkIO (pinger 0 n inbox 0 box >>= putMVar answer)
    s <- takeMVar answer
    takeMVar served
    putMVar result s
  s <- takeMVar result
  putStrLn ("pingpong rounds=" ++ show n ++ " sum=" ++ show s)
