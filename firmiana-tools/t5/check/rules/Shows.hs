-- R16: `show` at types of the project.
module Shows (shows_) where

import qualified Data.Map.Strict as Map

import qualified ShowTypes as T


shows_ :: [String]
shows_ =
  [ show (T.Key 3 4 "E:\"x\"")
  , show [T.CI, T.CS [T.CI, T.CS [], T.CR], T.CR]
  , show (Just (T.CS [T.CI]))
  , show (T.LInt (-3)) ++ show (T.LFloat (-1.5)) ++ show (T.LChar 10) ++ show (T.LString "a\nb") ++ show T.LUnit
  , show tree
  , show (Map.fromList [(1 :: Int, tree)])
  , show (T.Node { T._rep = T.CI, T.other' = Left (-1), T._deep = Nothing })
  , show (T.Wrapped (-4), [T.Wrapped 4])
  , "L" ++ show (T.LInt 7)
  , take 20 (show tree)
  , show (Own (Just (-1)) (T.LInt 2) 'c')
  , show (T.Pair 1 (T.CS []), T.Pair { T._right = T.CR, T._left = -5 })
  ]


data Own = Own (Maybe Int) T.Lit Char
  deriving (Show)


tree :: T.Tree
tree =
  T.Node (T.CS [T.CR]) (Right "x") (Just (T.Leaf (-2) (T.LInt (-2)) (Just (T.Leaf 1 (T.LFloat 2) Nothing))))
