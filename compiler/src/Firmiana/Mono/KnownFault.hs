{-# OPTIONS_GHC -Wall #-}
module Firmiana.Mono.KnownFault
  ( knownFault
  )
  where


-- FAULT INJECTION (`FIRMIANA_KNOWN_MUTATE=1`, firmiana-tests/checkfallback/run.py): the first function that Firmiana.Mono.Known was given
-- and that is in its result loses its parameters there: `checkClosed` must see it, and the program goes on without the result of the pass.


import System.Environment (lookupEnv)
import System.IO.Unsafe (unsafePerformIO)

import Firmiana.Mono.Ir


{-# NOINLINE planted #-}
planted :: Bool
planted =
  unsafePerformIO (fmap (== Just "1") (lookupEnv "FIRMIANA_KNOWN_MUTATE"))


-- | `before`: the clones that the pass was given
knownFault :: [MDef] -> [MDef] -> [MDef]
knownFault before after =
  if planted then go after else after
  where
    given = map mdClone before
    go ds =
      case ds of
        [] -> []
        d : rest
          | null (mdParams d) || mdClone d `notElem` given -> d : go rest
          | otherwise -> d { mdParams = [] } : rest
