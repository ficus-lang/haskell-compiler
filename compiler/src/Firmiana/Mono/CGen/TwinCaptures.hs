{-# OPTIONS_GHC -Wall #-}
module Firmiana.Mono.CGen.TwinCaptures
  ( differences
  , planted
  )
  where


-- INTEG-44 (docs/notes/FINAL-REVIEW-2.md, answer 1): a closure object holds the captured variables of its clone. Its entries
-- (Firmiana.Mono.CGen.Closures) pass them by position to the function that they call: the clone or its worker (CLO-RET 2), and the twin of
-- that function (Firmiana.Mono.Twin), which has a body of its own. So all of them must capture the same variables, by name and class. A
-- pass after Twin that changed one body alone would make C that gcc accepts and that takes one variable for another; no checker of the
-- bodies compares two of them. `differences` does, on the captures of the final clones, where an entry for the twin is written.


import qualified Data.List as List
import qualified Data.Map.Strict as Map
import System.Environment (lookupEnv)
import System.IO.Unsafe (unsafePerformIO)

import Firmiana.Mono.Class
import Firmiana.Mono.Ir
import Firmiana.Mono.Layout (classTag)


-- | the messages for a clone, the function that its closure enters and the twin of that; `caps`: the captures of the final clones.
-- terminal/src/CheckFallback.hs knows the pass by the first words
differences :: Map.Map CloneId [(String, Class)] -> MDef -> MDef -> MDef -> [String]
differences caps d target twin =
  [ "internal: twin captures: the closure of " ++ mdName d ++ " holds " ++ listed held ++ ", " ++ what ++ " takes " ++ listed taken
  | (what, x) <- [ ("its function", target), ("the twin", twin) ]
  , let taken = capsOf x
  , taken /= held
  ]
  where
    held = capsOf d
    capsOf x = Map.findWithDefault [] (mdClone x) caps
    listed vars = "(" ++ List.intercalate ", " [ name ++ " " ++ classTag c | (name, c) <- vars ] ++ ")"


-- FAULT INJECTION (FIRMIANA_TAIL_MUTATE, firmiana-tests/checkfallback/run.py): in the captures of every twin the first variable has another
-- name (`TwinName`), another class (`TwinClass`) or is missing (`TwinLoss`)
{-# NOINLINE fault #-}
fault :: Maybe String
fault =
  unsafePerformIO (lookupEnv "FIRMIANA_TAIL_MUTATE")


-- | the captures of the clones, with the fault that a test asks for
planted :: [MDef] -> Map.Map CloneId [(String, Class)] -> Map.Map CloneId [(String, Class)]
planted clones caps =
  case fault of
    Just "TwinName" -> change (\name c rest -> (name ++ "_other", c) : rest)
    Just "TwinClass" -> change (\name c rest -> (name, if c == CI64 then CF64 else CI64) : rest)
    Just "TwinLoss" -> change (\_ _ rest -> rest)
    _ -> caps
  where
    change f = List.foldl' (\m d -> if mdCapsOwned d then Map.adjust (first f) (mdClone d) m else m) caps clones
    first f vars =
      case vars of
        [] -> []
        (name, c) : rest -> f name c rest
