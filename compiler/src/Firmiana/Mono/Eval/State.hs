{-# OPTIONS_GHC -Wall #-}
module Firmiana.Mono.Eval.State
  ( Budgets(..)
  , St(..)
  , Stuck(..)
  , EM
  , stuck
  , tick
  , work
  , cells
  )
  where


-- Firmiana H22-1, H22-3 (docs/H22-DESIGN.md section 2.2): the state of the compile time evaluator and its budgets, in a module of
-- its own so that the kernels that call closures (Firmiana.Mono.Eval.Higher) can use it.


import Control.Monad.State.Strict (StateT(..), get, put)
import qualified Data.Map.Strict as Map
import qualified Data.Set as Set

import Firmiana.Mono.Eval.Value (Value)
import Firmiana.Mono.Ir (CloneId)


data Budgets =
  Budgets
    { bSteps :: Int        -- steps of one value
    , bTotal :: Int        -- steps of the build
    , bCells :: Int        -- cells made by one value
    , bDepth :: Int        -- nested calls (not tail calls)
    }


data St =
  St
    { stSteps :: Int
    , stLimit :: Int
    , stLimitIsBuild :: Bool            -- the limit is what is left of the build's budget
    , stCells :: Int
    , stDepth :: Int
    , stMemo :: Map.Map CloneId (Either String Value)    -- the top level values evaluated so far
    , stBusy :: Set.Set CloneId                           -- the values being evaluated (a cycle is stuck)
    , stKernels :: Set.Set String                         -- the kernels this value applied
    }


-- | why a value is stuck, and the steps it took until then (the state is lost with the failure)
data Stuck = Stuck String Int


type EM a = StateT St (Either Stuck) a


stuck :: String -> EM a
stuck why = StateT (\s -> Left (Stuck why (stSteps s)))


tick :: EM ()
tick = work 1


-- | n steps: a node is one; a kernel that reads a long string costs a step for every 16 characters (H22-3)
work :: Int -> EM ()
work n =
  do  s <- get
      if n > stLimit s - stSteps s
        then stuck (if stLimitIsBuild s then "the step budget of the build (FIRMIANA_CTE_TOTAL)" else "the step budget of a value (FIRMIANA_CTE_STEPS)")
        else put s { stSteps = stSteps s + n }


cells :: Int -> Int -> EM ()
cells limit n =
  do  s <- get
      if n > limit - stCells s
        then stuck "the cell budget of a value (FIRMIANA_CTE_CELLS)"
        else put s { stCells = stCells s + n }
