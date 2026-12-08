{-# OPTIONS_GHC -Wall #-}
{-# LANGUAGE TemplateHaskell #-}
module Ficus.Mono.FfiLoop
  ( usesLoop
  , ffiLoopRuntime
  )
  where


-- Ficus GUI-R4e (GUI planner rev 560, R4e items 2 and 3): the event loop's wait (runtime/fic_loop.h, Ficus.Mono.Loop) in every
-- program with C FFI sources, so a shim can call fic_post (from any thread) and watch fds of its own (fic_ffi_watch,
-- fic_ffi_unwatch: runtime/fic_ffi_loop.h, after fic_loop.h). Before R4e only a program with an asynchronous extern task or the
-- runner's stdin lines had the loop, so a shim of any other program that called fic_post did not link (a native .gui: gui-host
-- tests/ffi, probe 1). The C text of a program without user externs is unchanged; with them, the timer loop waits in poll instead of
-- nanosleep, which ends as before when nothing outside the program is pending (no post, hold or watch).


import Ficus.Mono.Embed (embedFiles)
import qualified Ficus.Mono.Extern as MonoExtern
import qualified Ficus.Mono.Loop as Loop


-- | the generated text needs the loop's wait: Loop.usesLoop, or a user extern (the program links C FFI sources)
usesLoop :: String -> Bool
usesLoop body =
  Loop.usesLoop body || MonoExtern.userExterns body


-- | runtime/fic_ffi_loop.h, after runtime/fic_loop.h, in a program with user externs (empty otherwise)
ffiLoopRuntime :: String -> String
ffiLoopRuntime body
  | MonoExtern.userExterns body = $(embedFiles [ "runtime/fic_ffi_loop.h" ]) ++ "\n"
  | otherwise = ""
