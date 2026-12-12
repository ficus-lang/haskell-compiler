{-# OPTIONS_GHC -Wall #-}
{-# LANGUAGE TemplateHaskell, PatternGuards #-}
module Ficus.Mono.Io
  ( ioSources
  , cliSource, consoleSource, clockSource
  , ioRuntime
  , ioRuntimeMt
  , runnerRuntime
  , runnerUsed
  , ioJsRuntime
  , usesIo
  , bodyUsesIo
  , patchSched
  , runtimeOwned
  )
  where


-- Ficus IO-a (docs/IO-DESIGN.md IO-D1 to IO-D3, IO-D9, IO-D14): the runtime owned modules `Cli` and `Console`.
--
-- * Their sources (overlay/Cli.fic, overlay/Console.fic) are written into the overlay directory of every build (Make.writeOverlay;
--   for JavaScript the rows of Ficus.JsOverlay), as `.fic` files, so their `extern task` declarations parse. A `.elm` module that
--   imports one gets MODULE NOT FOUND, as from elm0193 (ELM-STRICT: only the overlay answers the import).
-- * Their externs are the runtime's own: the C shims are runtime/fic_io.h, emitted before the scheduler by a program that reaches one
--   (`bodyUsesIo`), the JavaScript twins runtime/fic_io.js (Ficus.JsOverlay).
-- * Cli.exit stops the scheduler: `patchSched` makes the run queue and the timer loop stop once fic_io_code is set, and the teardown
--   drop the processes still queued, so the generated main tears down as at a natural end and returns the code.


import qualified Data.List as List

import Ficus.Mono.Embed (embedFiles, embedFilesMt)
import qualified Ficus.Mono.FileSystem as FileSystem
import Ficus.Mono.Ir


cliSource, consoleSource, clockSource :: String
cliSource = $(embedFiles [ "overlay/Cli.fic" ])
consoleSource = $(embedFiles [ "overlay/Console.fic" ])
clockSource = $(embedFiles [ "overlay/Clock.fic" ])


-- | (file name, text) of the modules, written beside FicOverlay.elm; a module of the same name in the project wins
ioSources :: [(FilePath, String)]
ioSources =
  [ ("Cli.fic", cliSource)
  , ("Console.fic", consoleSource)
  , ("Clock.fic", clockSource)
  , ("Io.fic", FileSystem.ioErrorSource)     -- IO-d (FileSystem.fic is written by Make.writeOverlay: its text depends on elm.json)
  ]


ioRuntime :: String
ioRuntime =
  $(embedFiles [ "runtime/fic_io.h" ])


-- | T1c-3 (M2): the same for an MT program with Concurrent's scheduler: the exit code is atomic, Cli.exit asks the workers to stop
ioRuntimeMt :: String
ioRuntimeMt =
  $(embedFilesMt [ "runtime/fic_io.h" ])


-- | IO-b: the runner's conventions (argv as flags, `port exit`), after runtime/fic_ports.h
runnerRuntime :: String
runnerRuntime =
  $(embedFiles [ "runtime/fic_runner.h" ])


-- | IO-b (IO-D4 items 1 and 3): the generated main of a program with flags or with an outgoing port `exit` uses the runner's
-- conventions (runtime/fic_runner.h); such a program gets runtime/fic_io.h too (argv, the stop of the scheduler, the exit code)
runnerUsed :: Bool -> [String] -> Bool
runnerUsed hasFlags outPorts =
  hasFlags || "exit" `elem` outPorts


ioJsRuntime :: String
ioJsRuntime =
  $(embedFiles [ "runtime/fic_io.js" ])


-- | the prefix of the shims' symbols
symbolPrefix :: String
symbolPrefix = "fic_io_"


-- | an extern symbol of runtime/fic_io.h, declared in a module that has the marker of the overlay's Cli or Console (the names of the
-- module's definitions): the reserved prefix `fic_` is allowed there
runtimeOwned :: String -> [String] -> Bool
runtimeOwned sym names =
  (symbolPrefix `List.isPrefixOf` sym && any (`elem` names) [ "ficCliBuiltin", "ficConsoleBuiltin", "ficClockBuiltin" ])
  || FileSystem.runtimeOwned sym names     -- IO-d: the shims of runtime/fic_fs.h


-- | the program calls a shim of runtime/fic_io.h (a kernel `ficus-ffi-task:<n>:fic_io_...` of Ficus.Mono.ExternTask)
usesIo :: [MDef] -> Bool
usesIo clones =
  any (maybe False used . mdBody) clones
  where
    used e = isIo (mNode e) || any used (children e)
    isIo n =
      case n of
        MKernel k _ | Just rest <- List.stripPrefix "ficus-ffi-task:" k -> symbolPrefix `List.isPrefixOf` drop 1 (dropWhile (/= ':') rest)
        _ -> False


-- | the generated text refers to a shim (its prototype is in the body), or its main records argv (IO-b: the runner's conventions)
bodyUsesIo :: String -> Bool
bodyUsesIo body =
  ("int " ++ symbolPrefix) `List.isInfixOf` body || "fic_io_args(argc, argv)" `List.isInfixOf` body


-- | runtime/fic_sched.h (or its Concurrent patch) with the stops of Cli.exit
patchSched :: String -> Either String String
patchSched text =
  do  t1 <- replaceOnce
              "  while (fic_rq_len != 0) {\n"
              "  while (fic_rq_len != 0 && fic_io_code < 0) {                /* IO-a: Cli.exit stops the turn (fic_io.h) */\n"
              text
      t2 <- replaceOnce
              "  while (fic_tm_len != 0) {\n    fic_timer t = fic_tm[0];\n"
              "  while (fic_tm_len != 0 && fic_io_code < 0) {                /* IO-a: Cli.exit stops the loop (fic_io.h) */\n    fic_timer t = fic_tm[0];\n"
              t1
      t3 <- replaceOnce
              "  free(fic_rq); fic_rq = NULL;"
              "  while (fic_rq_len != 0) { fic_ref q = fic_rq[fic_rq_head]; fic_rq_head = (fic_rq_head + 1) % fic_rq_cap; fic_rq_len--; FIC_RC_DROP(q); }   /* IO-a: queued at Cli.exit */\n  free(fic_rq); fic_rq = NULL;"
              t2
      return ("/* IO-a: fic_sched.h with the stops of Cli.exit (Ficus.Mono.Io.patchSched) */\n" ++ t3 ++ monotonic)
  where
    -- IO-b (IO-D13): Clock.monotonic, ms with a fraction since the loop's start (CLOCK_MONOTONIC; the virtual clock under FIC_TIME)
    monotonic =
      "\nint fic_io_monotonic(double *ok) { *ok = fic_loop_now(); return 0; }     /* IO-b: Clock.monotonic (fic_io.h) */\n"
    replaceOnce old new t =
      case breakOn old t of
        Just (a, b) | Nothing <- breakOn old b -> Right (a ++ new ++ b)
        _ -> Left ("internal: IO: the scheduler text has not exactly one `" ++ takeWhile (/= '\n') (dropWhile (== ' ') old) ++ "`")
    breakOn pat s = go "" s
      where
        go acc r
          | pat `List.isPrefixOf` r = Just (reverse acc, drop (length pat) r)
          | otherwise = case r of { [] -> Nothing; c : r' -> go (c : acc) r' }
