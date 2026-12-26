{-# OPTIONS_GHC -Wall #-}
{-# LANGUAGE TemplateHaskell, PatternGuards #-}
module Firmiana.Mono.Loop
  ( loopRuntime
  , usesLoop
  , patchSched
  )
  where


-- Firmiana IO-c (docs/IO-DESIGN.md IO-D10; E3-PORTS-DESIGN D14): the wait of the event loop (runtime/fmn_loop.h).
--
-- A program that has an asynchronous extern task (FFI-e2; Console's reads are ones) or whose runner reads stdin lines for
-- `port input` (runtime/fmn_runner.h, IO-D4 item 4) gets runtime/fmn_loop.h before the scheduler, and its fmn_sched.h gets the hooks
-- below: the posted work runs at the top of every turn, the timer loop waits in poll (the wake fd of fmn_post and the watched fds)
-- instead of nanosleep, a due timer polls the watched fds once first (so they are not starved), and after the last timer the loop
-- goes on while a source outside the program is pending (fmn_loop_busy). Under FMN_TIME the clock does not move while such a source
-- is pending. Every other program keeps its C text.


import qualified Data.List as List

import Firmiana.Mono.Embed (embedFiles)
import qualified Firmiana.Mono.ExternAsync as ExternAsync
import Data.List.Utils (breakOn)


loopRuntime :: String
loopRuntime =
  $(embedFiles
      [ "runtime/fmn_win_loop.h"   -- WIN-B: Windows only (the wake event, the stdin thread); empty elsewhere
      , "runtime/fmn_loop.h"
      , "runtime/fmn_win_wait.h"   -- WIN-B: Windows only (poll)
      ])


-- | the generated text needs the loop's wait: an asynchronous extern task, or the runner's stdin lines
usesLoop :: String -> Bool
usesLoop body =
  ExternAsync.usesAsync body || "fmn_runner_input();" `List.isInfixOf` body


-- | runtime/fmn_sched.h (after IO's and WEB-misc's patches, before ExternAsync's) with the hooks of runtime/fmn_loop.h
patchSched :: String -> Either String String
patchSched text =
  do  t1 <- replaceOnce
              "static FMN_UNUSED void fmn_sched_run(void) {\n"
              "static void fmn_sched_run_timers(void) {                         /* IO-c: fmn_sched_run below waits for the sources outside */\n"
              text
      t2 <- replaceOnce
              "    fmn_timer t = fmn_tm[0];\n"
              (unlines
                [ "    fmn_timer t;"
                , "    if (fmn_loop_drain()) continue;                             /* IO-c (FFI-e2): the posted work first (fmn_loop.h) */"
                , "    if (fmn_clock_virtual && fmn_loop_holds != 0) { fmn_loop_wait(-1.0); continue; }   /* IO-c: FMN_TIME waits for host threads */"
                , "    if (fmn_clock_virtual && fmn_loop_nw != 0 && fmn_loop_wait(0.0) != 0) continue;   /* IO-c: FMN_TIME takes ready input first */"
                , "    t = fmn_tm[0];"
                ])
              t1
      t3 <- replaceOnce
              "        nanosleep(&d, NULL);\n"
              "        (void)d; fmn_loop_wait(w);                               /* IO-c: a post or a watched fd ends the wait */\n"
              t2
      t4 <- replaceOnce
              "    t = fmn_tm_pop_at(0);\n"
              (unlines
                [ "    if (!fmn_clock_virtual && fmn_loop_nw != 0 && !fmn_loop_polled) { fmn_loop_polled = 1; fmn_loop_wait(0.0); continue; }   /* IO-c: the fds are not starved */"
                , "    fmn_loop_polled = 0;"
                , "    t = fmn_tm_pop_at(0);"
                ])
              t3
      t5 <- replaceOnce
              "/* ---- ports (step 7;"
              (unlines
                [ "/* IO-c: the timers; then, while a source outside the program is pending (a token, a watched fd), wait for it */"
                , "static FMN_UNUSED void fmn_sched_run(void) {"
                , "  for (;;) {"
                , "    fmn_sched_run_timers();"
                , "    if (fmn_loop_stopped()) break;"
                , "    if (fmn_loop_drain()) continue;"
                , "    if (!fmn_loop_busy()) break;"
                , "    fmn_loop_wait(-1.0);"
                , "  }"
                , "  fflush(stdout);"
                , "}"
                , ""
                ] ++ "/* ---- ports (step 7;")
              t4
      t6 <- replaceOnce
              "static FMN_UNUSED void fmn_platform_teardown(void) {\n  int i;\n"
              "static FMN_UNUSED void fmn_platform_teardown(void) {\n  int i;\n  fmn_loop_teardown();                                              /* IO-c: the watches */\n"
              t5
      return (header ++ t6)
  where
    header =
      unlines
        [ "/* IO-c: fmn_sched.h with the hooks of runtime/fmn_loop.h (Firmiana.Mono.Loop.patchSched) */"
        , "static int fmn_loop_polled;"
        , "static int fmn_loop_stopped(void) {"
        , "#ifdef FMN_IO_H"
        , "  return fmn_io_code >= 0;                                         /* Cli.exit, `port exit` */"
        , "#else"
        , "  return 0;"
        , "#endif"
        , "}"
        ]


replaceOnce :: String -> String -> String -> Either String String
replaceOnce old new text =
  case breakOn old text of
    Just (a, b) | Nothing <- breakOn old b -> Right (a ++ new ++ b)
    _ -> Left ("internal: Loop.patchSched: the scheduler text has not exactly one `" ++ takeWhile (/= '\n') (dropWhile (== ' ') old) ++ "`")
