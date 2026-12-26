{-# OPTIONS_GHC -Wall #-}
{-# LANGUAGE TemplateHaskell #-}
module Firmiana.Mono.MtExit
  ( exitRuntime
  )
  where


-- T1c-3 review S4 (docs/notes/T1C-3-REVIEW.md; runtime/fmn_mt_exit.h): in a program with workers `exit` is fmn_mt_exit, the one way to end
-- beside live threads. The text comes first in the C of such a program (after the feature macros): it names every system header of the
-- runtime and then defines the macro, so that no header is read after it.


import Firmiana.Mono.Embed (embedFiles)


-- | `workers`: an MT program with Concurrent's scheduler (runtime/fmn_mt_work.h); every other program's C is unchanged
exitRuntime :: Bool -> String
exitRuntime workers =
  if workers then $(embedFiles [ "runtime/fmn_mt_exit.h" ]) ++ "\n" else ""
