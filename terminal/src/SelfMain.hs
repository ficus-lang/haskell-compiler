module SelfMain
  ( main
  )
  where

-- T5-E1: the main of the translated compiler (ficus-tools/t5: its `main` is the program, as Main's): `make` and `init` only.
-- The Haskell compiler does not call it.

import Prelude hiding (init)

import qualified System.Environment as Env

import Commands (init, intro, make, outro)
import qualified Terminal


main :: IO ()
main =
  do  args <- Env.getArgs
      Terminal.app intro outro [ init, make ] args
