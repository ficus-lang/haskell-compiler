module Names
  ( numbers, texts, Literal(..), Token(..), never, main, (==>), (|>), (#)
  ) where

-- Names that clash in Firmiana, found by type checking the translation of the whole compiler (check.py --all).

infixr 5 ==>
infixl 1 |>
infixl 1 #


-- a type and a constructor of another type under one name

data Literal = Number Int | Flag Bool

data Token = Literal Literal | Word String | End


-- names that Basics exposes, `main`, an underscore with capitals

never :: Int -> Int
never n = n - 1

main :: Int
main = 7

_DEBUG :: Int
_DEBUG = 3

identity :: Int -> Int
identity n = n * 2


-- operators of the project keep apart, with their fixities

(==>) :: String -> Int -> (String, Int)
k ==> v = (k, v)

(|>) :: a -> (a -> b) -> b
x |> f = f x

(#) :: Int -> Int -> Int
a # b = a * 10 + b


-- constructors and cons in a binding

pair :: (Int, Wrap) -> Int
pair p =
  let (a, Wrap b) = p
      Wrap c = Wrap (a + b)
      whole@(Pair d e) = Pair c a
  in a + b * c + d - e + left whole

data Wrap = Wrap Int

data Pair = Pair { left :: Int, _right :: Int }

size :: Token -> Int
size token =
  case token of
    Literal (Number n) -> n
    Literal (Flag True) -> 1
    Literal (Flag False) -> 0
    Word w -> length w
    End -> never 0


numbers :: [[Int]]
numbers =
  [ [never 5, main, _DEBUG, identity 4]
  , map size [Literal (Number 8), Literal (Flag True), Literal (Flag False), Word "abc", End]
  , [1 # 2 # 3, 4 |> (# 5), snd ("a" ==> 1 + 2)]
  , [pair (2, Wrap 3)]
  ]


texts :: [String]
texts = [ fst ("key" ==> 1), concatMap fst ["b" ==> 2, "c" ==> 3] ]
