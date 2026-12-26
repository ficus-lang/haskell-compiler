{-# LANGUAGE PatternSynonyms #-}
module Kinds
  ( Check(..), Task(..), runTask, tick, failTask, Tree(..), Many(..)
  , Level, pattern Low, pattern Mid, pattern High, pattern Range, levelOf
  , traverseTree, walk, collect, twice, every, indexed
  , never, widest
  ) where

-- Types with instances (R25), functions over any monad (R18) and pattern synonyms, used from another module.

import Control.Monad (ap)


-- an Applicative that collects failures; its Monad stops at the first

data Check e a
  = Bad [e]
  | Good a

instance Functor (Check e) where
  fmap func check =
    case check of
      Good a -> Good (func a)
      Bad es -> Bad es

instance Applicative (Check e) where
  pure = Good
  (<*>) checkFunc check =
    case checkFunc of
      Good func -> fmap func check
      Bad es ->
        case check of
          Good _ -> Bad es
          Bad es2 -> Bad (es ++ es2)

instance Monad (Check e) where
  (>>=) check next =
    case check of
      Good a -> next a
      Bad es -> Bad es


-- a step type with a state of its own, like the compiler's own parsers

newtype Task a =
  Task (Int -> Step a)

data Step a
  = Done a Int
  | Failed String

instance Functor Task where
  fmap func (Task task) =
    Task $ \n ->
      case task n of
        Done a n1 -> Done (func a) n1
        Failed message -> Failed message

instance Applicative Task where
  pure a = Task $ \n -> Done a n
  (<*>) = ap

instance Monad Task where
  return = pure
  Task task >>= next =
    Task $ \n ->
      case task n of
        Done a n1 -> case next a of Task more -> more n1
        Failed message -> Failed message

runTask :: Task a -> Either String (a, Int)
runTask (Task task) =
  case task 0 of
    Done a n -> Right (a, n)
    Failed message -> Left message

tick :: Int -> Task Int
tick by = Task $ \n -> Done n (n + by)

failTask :: String -> Task a
failTask message = Task $ \_ -> Failed message


-- Foldable and Traversable

data Many a = Many a [a]

instance Functor Many where
  fmap func (Many x xs) = Many (func x) (map func xs)

instance Foldable Many where
  foldr step state (Many x xs) = step x (foldr step state xs)

instance Traversable Many where
  traverse func (Many x xs) = Many <$> func x <*> traverse func xs


data Tree a = Leaf | Node (Tree a) a (Tree a)

instance Functor Tree where
  fmap _ Leaf = Leaf
  fmap func (Node l a r) = Node (fmap func l) (func a) (fmap func r)


-- R18: any functor, any monad, any monoid

traverseTree :: (Applicative f) => (a -> f b) -> Tree a -> f (Tree b)
traverseTree func tree =
  case tree of
    Leaf -> pure Leaf
    Node l a r -> Node <$> traverseTree func l <*> func a <*> traverseTree func r

walk :: (Monad m) => (Int -> m Int) -> Int -> [Int] -> m [Int]
walk func state list =
  case list of
    [] -> return []
    x : xs ->
      do  y <- func (state + x)
          ys <- walk func y xs
          return (y : ys)

-- passes its functions on
twice :: (Monad m) => (Int -> m Int) -> [Int] -> m ([Int], [Int])
twice func list =
  do  a <- walk func 0 list
      b <- walk func 1 list
      return (a, b)

every :: (Monad m) => (a -> m ()) -> [Many a] -> m Int
every func lists =
  do  mapM_ (mapM_ func) lists
      return (length lists)

indexed :: (Applicative f) => (Int -> a -> f b) -> [a] -> f [b]
indexed func list = sequenceA (zipWith func [0 ..] list)

collect :: (Monoid m) => (a -> m) -> Tree a -> m
collect func tree =
  case tree of
    Leaf -> mempty
    Node l a r -> collect func l <> func a <> collect func r


-- pattern synonyms

newtype Level = Level Int
  deriving (Eq)

data Span = Span Int Int

{-# COMPLETE Low, Mid, High #-}
pattern Low, Mid, High :: Level
pattern Low = Level 1
pattern Mid = Level 2
pattern High <- Level _ where High = Level 3

pattern Range :: a -> b -> Maybe (a, b)
pattern Range a b = Just (a, b)

levelOf :: Int -> Level
levelOf n = if n < 3 then Level n else High

-- the same name as in Names: NameUse imports `widest` under the alias of Names

never :: Int
never = 40

widest :: Int
widest = never + 2
