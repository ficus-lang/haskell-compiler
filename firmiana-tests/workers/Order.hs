-- ThreadSafe.Workers by itself: the results in the order of the list, all of the list, and of several exceptions the first in the list.
-- run.py runs it with FIRMIANA_WORKERS set
module Main (main) where

import Control.Exception (ErrorCall(..), evaluate, try)
import Control.Monad (forM_, unless)
import System.Exit (exitFailure)

import ThreadSafe.Workers (mapParts)


main :: IO ()
main =
  do  forM_ [0, 1, 7, 8, 9, 100, 1000 :: Int] $ \n ->
        do  let xs = [1 .. n]
            parts <- mapParts (\ys -> sum ys `seq` ()) (map slow) xs
            check ("order of " ++ show n) (concat parts == map slow xs)
      forM_ [[900], [3], [100, 101], [999, 500, 20], [1 ..  1000]] $ \bad ->
        do  r <- try (mapParts (\ys -> sum ys `seq` ()) (map (\x -> if x `elem` bad then error (show x) else slow x)) [1 .. 1000 :: Int] >>= evaluate . length)
            check ("first of " ++ show (take 3 bad)) (case r of { Left (ErrorCall m) -> m == show (minimum bad); Right _ -> False })
      putStrLn "order ok"


-- the first items take longest, so that a later part ends before an earlier one
slow :: Int -> Int
slow x =
  foldr (\k s -> (s + k) `mod` 1000003) x [1 .. if x < 50 then 20000 else 10]


check :: String -> Bool -> IO ()
check what ok =
  unless ok (putStrLn ("wrong: " ++ what) >> exitFailure)
