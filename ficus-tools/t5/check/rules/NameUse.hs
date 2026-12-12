module NameUse (numbers, texts) where

-- The names of Names from outside.

import qualified Names as N
import Names (Literal(..), Token(Literal, End), never, (==>), (#))


infixr 5 |>

(|>) :: Int -> [Int] -> [Int]
x |> xs = x + 1 : xs


count :: [Token] -> Int
count ts = length [ () | Literal (Number _) <- ts ]


numbers :: [[Int]]
numbers =
  [ [count [Literal (Number 1), End, Literal (Flag True), N.Word "x"], never 3, N.main, 7 # 8]
  , 1 |> 2 |> []
  , [5 N.|> never]
  , concat (take 1 N.numbers)
  ]


texts :: [String]
texts = [fst ("outside" ==> 0)]
