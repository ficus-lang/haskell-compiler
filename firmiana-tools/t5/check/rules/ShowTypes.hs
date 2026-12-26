module ShowTypes where

import Data.Word (Word64)


data Key = Key !Word64 !Word64 String
  deriving (Eq, Ord, Show)

data Class = CI | CR | CS [Class]
  deriving (Eq, Ord, Show)

data Lit = LInt Integer | LFloat Double | LChar Int | LString String | LUnit
  deriving (Eq, Show)

newtype Wrapped = Wrapped Int
  deriving (Show)

data Tree
  = Leaf Int Lit (Maybe Tree)
  | Node { _rep :: Class, other' :: Either Int String, _deep :: Maybe Tree }
  deriving (Show)

-- an alias in Firmiana
data Pair = Pair { _left :: Int, _right :: Class }
  deriving (Eq, Show)
