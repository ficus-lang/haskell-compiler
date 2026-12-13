-- | Cases for HeldPlugin, by number. `held`: the plain program prints a result, the one with the plugin must stop with the word `held`,
-- for a value that nothing looks at. `same`: both must print the same.
module Main where

import qualified Data.Map as Map
import System.Environment (getArgs)

data T = T Int [Int]
data R = R { _a :: Int, b :: String }

-- the project has such a type (Data.NonEmptyList): its fmap is its own
data List a = List a [a]
instance Functor List where fmap f (List x xs) = List (f x) (map f xs)

size :: T -> Int
size (T _ xs) = length xs

with :: (Int -> Bool) -> Bool
with f = f held
{-# NOINLINE with #-}

held :: a
held = error "held"
{-# NOINLINE held #-}

cases :: Int -> [(String, IO ())]
cases n =
  [ ("held", print (size (T held [n])))
  , ("held", putStrLn (b R { _a = held, b = "x" }))
  , ("held", print (fst (n, held :: Int)))
  , ("held", print (length [n, held, n]))
  , ("held", print (with (const True)))
  , ("held", print (length (map (\x -> if x > n then held else x) [n, n + 1])))
  , ("held", print (Map.size (Map.insert n (held :: Int) Map.empty)))
  , ("held", print (maybe 0 (const n) (fmap (\_ -> held :: Int) (Just n))))
  , ("held", (pure held :: IO Int) >> print n)
  , ("held", print (length ((\x -> if x > n then held else x) <$> [n, n + 1])))
  , ("held", print (either id (const n) ((\_ -> held :: Int) <$> (Right n :: Either Int Int))))
  , ("held", print (fst ((\_ -> held :: Int) <$> (n, n))))
  , ("held", print (length (zipWith (\_ _ -> held :: Int) [n] [n])))
  , ("same", case fmap (+ 1) (List n [n, n]) of List x xs -> print (x, xs))
  , ("same", case (+ 1) <$> List n [n, n] of List x xs -> print (x, xs))
  , ("same", print (size (T n [n .. 12]), take 3 (zip [0 :: Int ..] "abc"), Map.toList (Map.insertWith (++) n "a" (Map.singleton n "b"))))
  , ("same", print (zip "abc" (map (+ 1) [n ..])))
  , ("same", print (let x = held :: Int in if n < 0 then x else n))
  ]

main :: IO ()
main = do
  args <- getArgs
  case args of
    [k] -> snd (cases (length args) !! read k)
    _ -> mapM_ (putStrLn . fst) (cases 1)
