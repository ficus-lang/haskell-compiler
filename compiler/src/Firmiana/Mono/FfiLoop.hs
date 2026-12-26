{-# OPTIONS_GHC -Wall #-}
{-# LANGUAGE TemplateHaskell #-}
module Firmiana.Mono.FfiLoop
  ( usesLoop
  , ffiLoopRuntime
  )
  where


-- Firmiana GUI-R4e (GUI planner rev 560, R4e items 2 and 3): the event loop's wait (runtime/fmn_loop.h, Firmiana.Mono.Loop) in every
-- program with C FFI sources, so a shim can call fmn_post (from any thread) and watch fds of its own (fmn_ffi_watch,
-- fmn_ffi_unwatch: runtime/fmn_ffi_loop.h, after fmn_loop.h). Before R4e only a program with an asynchronous extern task or the
-- runner's stdin lines had the loop, so a shim of any other program that called fmn_post did not link (a native .gui: gui-host
-- tests/ffi, probe 1). The C text of a program without user externs is unchanged; with them, the timer loop waits in poll instead of
-- nanosleep, which ends as before when nothing outside the program is pending (no post, hold or watch).


import Firmiana.Mono.Embed (embedFiles)
import qualified Firmiana.Mono.Extern as MonoExtern
import qualified Firmiana.Mono.Loop as Loop


-- | the generated text needs the loop's wait: Loop.usesLoop, or a user extern (the program links C FFI sources)
usesLoop :: String -> Bool
usesLoop body =
  Loop.usesLoop body || MonoExtern.userExterns body


-- | runtime/fmn_ffi_loop.h, after runtime/fmn_loop.h, in a program with user externs (empty otherwise)
ffiLoopRuntime :: String -> String
ffiLoopRuntime body
  | MonoExtern.userExterns body = $(embedFiles [ "runtime/fmn_ffi_loop.h" ]) ++ "\n"
  | otherwise = ""
