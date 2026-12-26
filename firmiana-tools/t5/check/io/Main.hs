-- The program for R23: translated completely, with `main`, and run with the same arguments as the Haskell program. Everything it
-- prints, stderr and the exit code must be equal. The loops run 1,000,000 rounds with a small stack.
module Main (main) where

import Control.Exception (IOException, SomeException, bracket, bracketOnError, bracket_, catch, evaluate, finally, handle, onException, throwIO, try)
import Control.Monad (filterM, foldM, forM, forM_, forever, replicateM, replicateM_, unless, void, when, zipWithM, zipWithM_, (>=>))
import qualified Data.Map.Strict as Map
import System.Environment (getArgs, lookupEnv)
import System.Exit (ExitCode(..), exitFailure, exitSuccess, exitWith)
import System.IO.Error (ioeGetFileName, isDoesNotExistError)

import qualified Loops


main :: IO ()
main =
  do  args <- getArgs
      case args of
        [] -> effects
        ["exit", "0"] -> exitSuccess
        ["exit", "1"] -> putStr "no newline" >> exitFailure
        ["exit", n] -> exitWith (ExitFailure (length n + 5))
        ["fail"] -> putStrLn "before" >> ioError (userError "it failed") >> putStrLn "never"
        ["fail", text] -> fail text
        ["cleanup"] -> (putStrLn "work" >> exitWith (ExitFailure 9)) `finally` putStrLn "cleanup"
        ["env"] -> lookupEnv "T5_IO_TEST" >>= maybe (putStrLn "unset") putStrLn
        ["loop", which, n] -> Loops.run which (read' n)
        _ -> putStrLn "usage"


read' :: String -> Int
read' = foldl (\n c -> n * 10 + (fromEnum c - 48)) 0


say :: String -> IO ()
say =
  putStrLn


-- says what it returns
step :: Show a => String -> a -> IO a
step name value =
  do  putStrLn ("step " ++ name)
      return value


boom :: String -> IO a
boom name =
  do  putStrLn ("boom " ++ name)
      ioError (userError name)


effects :: IO ()
effects =
  do  monad
      loops
      failures
      cleanups
      laziness


monad :: IO ()
monad =
  do  a <- step' "a" 1
      let b = a + 1
      c <- (+) <$> step' "c1" b <*> step' "c2" 10
      say (show (a, b, c))
      d <- step' "d1" 1 *> step' "d2" 2
      e <- step' "e1" 1 <* step' "e2" 2
      f <- fmap (* 2) (step' "f" 21)
      g <- step' "g" 3 >>= \x -> return (x * x)
      h <- (step' "h1" >=> \x -> step' "h2" (x + 1)) 7
      void (step' "i" 0)
      say (show [d, e, f, g, h])
      when (a == 1) $ say "when"
      unless (a == 1) $ say "unless"
      case b of
        2 | c > 100 -> say "big"
          | otherwise -> say "small"
        _ -> return ()
  where
    step' :: String -> Int -> IO Int
    step' name value = putStrLn ("step " ++ name) >> return value


loops :: IO ()
loops =
  do  forM_ [1, 2, 3 :: Int] $ \n -> say ("forM_ " ++ show n)
      mapM_ say (Map.keys table)
      mapM_ (say . show) table
      forM_ (Just "just") say
      forM_ (Map.toList table) $ \(k, v) ->
        when (v > 1) $ say (k ++ "=" ++ show v)
      xs <- forM [3, 4 :: Int] (\n -> say ("forM " ++ show n) >> return (n * n))
      m <- Map.traverseWithKey (\k v -> do { say k; return (length k + v) }) table
      t <- traverse (\v -> say ("traverse " ++ show v) >> return (v + 1)) table
      say (show (xs, Map.toList m, Map.toList t))
      s <- foldM (\acc n -> say ("foldM " ++ show acc) >> return (acc + n)) 0 [1, 2, 3 :: Int]
      ys <- filterM (\n -> say ("filterM " ++ show n) >> return (odd n)) [1, 2, 3 :: Int]
      zs <- zipWithM (\a b -> say ("zip " ++ show (a * b)) >> return (a + b)) [1, 2] [3, 4 :: Int]
      zipWithM_ (\a b -> say (a ++ b)) ["a", "b"] ["c", "d", "e"]
      sequence_ [say "s1", say "s2"]
      rs <- sequence [return 1, say "in the middle" >> return (2 :: Int)]
      replicateM_ 2 (say "again")
      cs <- replicateM 2 (say "copy" >> return 'c')
      say (show (s, ys, zs, rs, cs))
      counted 3
  where
    table = Map.fromList [("one", 1), ("two", 2), ("three", 3 :: Int)]
    counted :: Int -> IO ()
    counted n =
      if n == 0 then say "zero" else do
        say (show n)
        counted (n - 1)


failures :: IO ()
failures =
  do  a <- try (boom "a") :: IO (Either IOException Int)
      say (either (\e -> "Left " ++ show e) (\n -> "Right " ++ show n) a)
      b <- try (step "b" 2) :: IO (Either IOException Int)
      say (either show show b)
      c <- try (exitWith (ExitFailure 4)) :: IO (Either SomeException ())
      say (either show show c)
      d <- try (throwIO (userError "d")) :: IO (Either SomeException Int)
      say (either show show d)
      -- an exit is no IOException
      e <- try (exitInside `catch` ignored) :: IO (Either SomeException ())
      say (either show show e)
      boom "f" `catch` ignored
      handle (\x -> say ("handled " ++ show (x :: IOException))) (boom "g" >> say "never")
      (say "h" >> return ()) `catch` \x -> say (show (x :: SomeException))
      i <- try (forM_ [1 .. 9 :: Int] (\n -> if n > 3 then boom (show n) else say (show n))) :: IO (Either IOException ())
      case i of
        Left x | isDoesNotExistError x -> say "does not exist"
               | otherwise -> say (show (ioeGetFileName x))
        Right () -> say "no failure"
      -- what comes after a failure does not run
      j <- try ((,) <$> boom "j" <*> step "never" 'x') :: IO (Either IOException ((), Char))
      say (either show show j)
      -- a failure in the handler goes on
      k <- try (boom "k1" `catch` \x -> say (show (x :: IOException)) >> boom "k2") :: IO (Either IOException ())
      say (either show show k)
      n <- evaluate (length "four")
      say (show n)
      code (ExitFailure 2)
      code ExitSuccess
  where
    exitInside = exitWith ExitSuccess :: IO ()
    ignored :: IOException -> IO ()
    ignored x = say ("ignored " ++ show x)
    code c =
      case c of
        ExitSuccess -> say "success"
        ExitFailure m -> say ("failure " ++ show m)


cleanups :: IO ()
cleanups =
  do  a <- step "work" 'a' `finally` say "cleanup"
      say (show a)
      quiet ((boom "b" :: IO ()) `finally` say "cleanup")
      quiet ((boom "c1" :: IO ()) `finally` (boom "c2" :: IO ()))
      quiet (step "d" 'd' `finally` (boom "cleanup" :: IO ()))
      quiet (boom "e" `onException` say "only after a failure" :: IO ())
      f <- step "f" 'f' `onException` say "never"
      g <- bracket (step "acquire" 1) (\r -> say ("release " ++ show r)) (\r -> say "use" >> return (r + 1 :: Int))
      say (show (f, g))
      quiet (bracket (step "acquire" 'r') (\_ -> say "release") (\_ -> boom "use" :: IO ()))
      quiet (bracket (boom "acquire") (\r -> say ("never " ++ show (r :: Int))) (\_ -> say "never"))
      quiet (bracket_ (say "before") (say "after") (boom "between" :: IO ()))
      quiet (bracketOnError (step "acquire" 'r') (\_ -> say "undo") (\_ -> boom "use" :: IO ()))
      h <- bracketOnError (step "acquire" 'r') (\_ -> say "never") (\r -> return [r, 'h'])
      say h
  where
    quiet :: IO a -> IO ()
    quiet action =
      do  r <- try (void action)
          case r of
            Left x -> say ("failed: " ++ show (x :: IOException))
            Right () -> say "fine"


-- what Haskell does not evaluate must not end the program
laziness :: IO ()
laziness =
  do  when (length (show 1) > 5) $ crash "when"
      unless True $ crash "unless"
      r <- try (boom "first" *> crash "second") :: IO (Either IOException ())
      say (either show show r)
      s <- try ((,) <$> boom "third" <*> crash "fourth") :: IO (Either IOException ((), ()))
      say (either show show s)
      mapM_ crash ([] :: [String])
      t <- try (forever (boom "once")) :: IO (Either IOException ())
      say (either show show t)
  where
    crash :: String -> IO ()
    crash name = error ("evaluated: " ++ name)
