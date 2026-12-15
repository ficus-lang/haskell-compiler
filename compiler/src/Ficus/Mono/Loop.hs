{-# OPTIONS_GHC -Wall #-}
{-# LANGUAGE TemplateHaskell, PatternGuards #-}
module Ficus.Mono.Loop
  ( loopRuntime
  , usesLoop
  , patchSched
  )
  where


-- Ficus IO-c (docs/IO-DESIGN.md IO-D10; E3-PORTS-DESIGN D14): the wait of the event loop (runtime/fic_loop.h).
--
-- A program that has an asynchronous extern task (FFI-e2; Console's reads are ones) or whose runner reads stdin lines for
-- `port input` (runtime/fic_runner.h, IO-D4 item 4) gets runtime/fic_loop.h before the scheduler, and its fic_sched.h gets the hooks
-- below: the posted work runs at the top of every turn, the timer loop waits in poll (the wake fd of fic_post and the watched fds)
-- instead of nanosleep, a due timer polls the watched fds once first (so they are not starved), and after the last timer the loop
-- goes on while a source outside the program is pending (fic_loop_busy). Under FIC_TIME the clock does not move while such a source
-- is pending. Every other program keeps its C text.


import qualified Data.List as List

import Ficus.Mono.Embed (embedFiles)
import qualified Ficus.Mono.ExternAsync as ExternAsync
import Data.List.Utils (breakOn)


loopRuntime :: String
loopRuntime =
  $(embedFiles
      [ "runtime/fic_win_loop.h"   -- WIN-B: Windows only (the wake event, the stdin thread); empty elsewhere
      , "runtime/fic_loop.h"
      , "runtime/fic_win_wait.h"   -- WIN-B: Windows only (poll)
      ])


-- | the generated text needs the loop's wait: an asynchronous extern task, or the runner's stdin lines
usesLoop :: String -> Bool
usesLoop body =
  ExternAsync.usesAsync body || "fic_runner_input();" `List.isInfixOf` body


-- | runtime/fic_sched.h (after IO's and WEB-misc's patches, before ExternAsync's) with the hooks of runtime/fic_loop.h
patchSched :: String -> Either String String
patchSched text =
  do  t1 <- replaceOnce
              "static FIC_UNUSED void fic_sched_run(void) {\n"
              "static void fic_sched_run_timers(void) {                         /* IO-c: fic_sched_run below waits for the sources outside */\n"
              text
      t2 <- replaceOnce
              "    fic_timer t = fic_tm[0];\n"
              (unlines
                [ "    fic_timer t;"
                , "    if (fic_loop_drain()) continue;                             /* IO-c (FFI-e2): the posted work first (fic_loop.h) */"
                , "    if (fic_clock_virtual && fic_loop_holds != 0) { fic_loop_wait(-1.0); continue; }   /* IO-c: FIC_TIME waits for host threads */"
                , "    if (fic_clock_virtual && fic_loop_nw != 0 && fic_loop_wait(0.0) != 0) continue;   /* IO-c: FIC_TIME takes ready input first */"
                , "    t = fic_tm[0];"
                ])
              t1
      t3 <- replaceOnce
              "        nanosleep(&d, NULL);\n"
              "        (void)d; fic_loop_wait(w);                               /* IO-c: a post or a watched fd ends the wait */\n"
              t2
      t4 <- replaceOnce
              "    t = fic_tm_pop_at(0);\n"
              (unlines
                [ "    if (!fic_clock_virtual && fic_loop_nw != 0 && !fic_loop_polled) { fic_loop_polled = 1; fic_loop_wait(0.0); continue; }   /* IO-c: the fds are not starved */"
                , "    fic_loop_polled = 0;"
                , "    t = fic_tm_pop_at(0);"
                ])
              t3
      t5 <- replaceOnce
              "/* ---- ports (step 7;"
              (unlines
                [ "/* IO-c: the timers; then, while a source outside the program is pending (a token, a watched fd), wait for it */"
                , "static FIC_UNUSED void fic_sched_run(void) {"
                , "  for (;;) {"
                , "    fic_sched_run_timers();"
                , "    if (fic_loop_stopped()) break;"
                , "    if (fic_loop_drain()) continue;"
                , "    if (!fic_loop_busy()) break;"
                , "    fic_loop_wait(-1.0);"
                , "  }"
                , "  fflush(stdout);"
                , "}"
                , ""
                ] ++ "/* ---- ports (step 7;")
              t4
      t6 <- replaceOnce
              "static FIC_UNUSED void fic_platform_teardown(void) {\n  int i;\n"
              "static FIC_UNUSED void fic_platform_teardown(void) {\n  int i;\n  fic_loop_teardown();                                              /* IO-c: the watches */\n"
              t5
      return (header ++ t6)
  where
    header =
      unlines
        [ "/* IO-c: fic_sched.h with the hooks of runtime/fic_loop.h (Ficus.Mono.Loop.patchSched) */"
        , "static int fic_loop_polled;"
        , "static int fic_loop_stopped(void) {"
        , "#ifdef FIC_IO_H"
        , "  return fic_io_code >= 0;                                         /* Cli.exit, `port exit` */"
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
