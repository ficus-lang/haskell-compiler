{-# OPTIONS_GHC -Wall #-}
{-# LANGUAGE TemplateHaskell, PatternGuards #-}
module Firmiana.Mono.Io
  ( ioSources
  , cliSource, consoleSource, clockSource
  , ioRuntime
  , ioRuntimeMt
  , runnerRuntime
  , runnerUsed
  , ioJsRuntime
  , exitJsRuntime
  , usesIo
  , bodyUsesIo
  , patchSched
  , runtimeOwned
  )
  where


-- Firmiana IO-a (docs/IO-DESIGN.md IO-D1 to IO-D3, IO-D9, IO-D14): the runtime owned modules `Cli` and `Console`.
--
-- * Their sources (overlay/Cli.fmn, overlay/Console.fmn) are written into the overlay directory of every build (Make.writeOverlay;
--   for JavaScript the rows of Firmiana.JsOverlay), as `.fmn` files, so their `extern task` declarations parse. A `.elm` module that
--   imports one gets MODULE NOT FOUND, as from elm0193 (ELM-STRICT: only the overlay answers the import).
-- * Their externs are the runtime's own: the C shims are runtime/fmn_io.h, emitted before the scheduler by a program that reaches one
--   (`bodyUsesIo`), the JavaScript twins runtime/fmn_io.js (Firmiana.JsOverlay).
-- * Cli.exit stops the scheduler: `patchSched` makes the run queue and the timer loop stop once fmn_io_code is set, and the teardown
--   drop the processes still queued, so the generated main tears down as at a natural end and returns the code.


import qualified Data.List as List

import Firmiana.Mono.Embed (embedFiles, embedFilesMt)
import qualified Firmiana.Mono.FileSystem as FileSystem
import Firmiana.Mono.Ir
import Data.List.Utils (breakOn)


cliSource, consoleSource, clockSource :: String
cliSource = $(embedFiles [ "overlay/Cli.fmn" ])
consoleSource = $(embedFiles [ "overlay/Console.fmn" ])
clockSource = $(embedFiles [ "overlay/Clock.fmn" ])


-- | (file name, text) of the modules, written beside FmnOverlay.elm; a module of the same name in the project wins
ioSources :: [(FilePath, String)]
ioSources =
  [ ("Cli.fmn", cliSource)
  , ("Console.fmn", consoleSource)
  , ("Clock.fmn", clockSource)
  , ("Io.fmn", FileSystem.ioErrorSource)     -- IO-d (FileSystem.fmn is written by Make.writeOverlay: its text depends on elm.json)
  ]


ioRuntime :: String
ioRuntime =
  $(embedFiles [ "runtime/fmn_io.h" ])


-- | T1c-3 (M2): the same for an MT program with Concurrent's scheduler: the exit code is atomic, Cli.exit asks the workers to stop
ioRuntimeMt :: String
ioRuntimeMt =
  $(embedFilesMt [ "runtime/fmn_io.h" ])


-- | IO-b: the runner's conventions (argv as flags, `port exit`), after runtime/fmn_ports.h
runnerRuntime :: String
runnerRuntime =
  $(embedFiles [ "runtime/fmn_runner.h" ])


-- | IO-b (IO-D4 items 1 and 3): the generated main of a program with flags or with an outgoing port `exit` uses the runner's
-- conventions (runtime/fmn_runner.h); such a program gets runtime/fmn_io.h too (argv, the stop of the scheduler, the exit code)
runnerUsed :: Bool -> [String] -> Bool
runnerUsed hasFlags outPorts =
  hasFlags || "exit" `elem` outPorts


ioJsRuntime :: String
ioJsRuntime =
  $(embedFiles [ "runtime/fmn_io.js" ])


-- | the chunk of Cli.exit (after runtime/fmn_io.js)
exitJsRuntime :: String
exitJsRuntime =
  $(embedFiles [ "runtime/fmn_exit.js" ])


-- | the prefix of the shims' symbols
symbolPrefix :: String
symbolPrefix = "fmn_io_"


-- | an extern symbol of runtime/fmn_io.h, declared in a module that has the marker of the overlay's Cli or Console (the names of the
-- module's definitions): the reserved prefix `fmn_` is allowed there
runtimeOwned :: String -> [String] -> Bool
runtimeOwned sym names =
  (symbolPrefix `List.isPrefixOf` sym && any (`elem` names) [ "fmnCliBuiltin", "fmnConsoleBuiltin", "fmnClockBuiltin" ])
  || FileSystem.runtimeOwned sym names     -- IO-d: the shims of runtime/fmn_fs.h


-- | the program calls a shim of runtime/fmn_io.h (a kernel `firmiana-ffi-task:<n>:fmn_io_...` of Firmiana.Mono.ExternTask)
usesIo :: [MDef] -> Bool
usesIo clones =
  any (maybe False used . mdBody) clones
  where
    used e = isIo (mNode e) || any used (children e)
    isIo n =
      case n of
        MKernel k _ | Just rest <- List.stripPrefix "firmiana-ffi-task:" k -> symbolPrefix `List.isPrefixOf` drop 1 (dropWhile (/= ':') rest)
        _ -> False


-- | the generated text refers to a shim (its prototype is in the body), or its main records argv (IO-b: the runner's conventions)
bodyUsesIo :: String -> Bool
bodyUsesIo body =
  ("int " ++ symbolPrefix) `List.isInfixOf` body || "fmn_io_args(argc, argv)" `List.isInfixOf` body


-- | runtime/fmn_sched.h (or its Concurrent patch) with the stops of Cli.exit
patchSched :: String -> Either String String
patchSched text =
  do  t1 <- replaceOnce
              "  while (fmn_rq_len != 0) {\n"
              "  while (fmn_rq_len != 0 && fmn_io_code < 0) {                /* IO-a: Cli.exit stops the turn (fmn_io.h) */\n"
              text
      t2 <- replaceOnce
              "  while (fmn_tm_len != 0) {\n    fmn_timer t = fmn_tm[0];\n"
              "  while (fmn_tm_len != 0 && fmn_io_code < 0) {                /* IO-a: Cli.exit stops the loop (fmn_io.h) */\n    fmn_timer t = fmn_tm[0];\n"
              t1
      t3 <- replaceOnce
              "  free(fmn_rq); fmn_rq = NULL;"
              "  while (fmn_rq_len != 0) { fmn_ref q = fmn_rq[fmn_rq_head]; fmn_rq_head = (fmn_rq_head + 1) % fmn_rq_cap; fmn_rq_len--; FMN_RC_DROP(q); }   /* IO-a: queued at Cli.exit */\n  free(fmn_rq); fmn_rq = NULL;"
              t2
      return ("/* IO-a: fmn_sched.h with the stops of Cli.exit (Firmiana.Mono.Io.patchSched) */\n" ++ t3 ++ monotonic)
  where
    -- IO-b (IO-D13): Clock.monotonic, ms with a fraction since the loop's start (CLOCK_MONOTONIC; the virtual clock under FMN_TIME)
    monotonic =
      "\nint fmn_io_monotonic(double *ok) { *ok = fmn_loop_now(); return 0; }     /* IO-b: Clock.monotonic (fmn_io.h) */\n"
    replaceOnce old new t =
      case breakOn old t of
        Just (a, b) | Nothing <- breakOn old b -> Right (a ++ new ++ b)
        _ -> Left ("internal: IO: the scheduler text has not exactly one `" ++ takeWhile (/= '\n') (dropWhile (== ' ') old) ++ "`")
