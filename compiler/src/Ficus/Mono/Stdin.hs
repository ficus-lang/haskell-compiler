{-# OPTIONS_GHC -Wall #-}
{-# LANGUAGE TemplateHaskell #-}
module Ficus.Mono.Stdin
  ( consoleSource
  , stdinRuntime
  , stdinJsRuntime
  , bodyUsesStdin
  , runnerInputUsed
  , runnerInputRuntime
  , wasmRefusal
  )
  where


-- Ficus IO-c (docs/IO-DESIGN.md IO-D6, IO-D7, IO-D10, "Lines"): Console's reads of stdin, and the runner's `port input`.
--
-- * Console's reads are `extern task async` declarations (overlay/Console.fic; FFI-e2) whose shims are runtime/fic_stdin.h, emitted
--   after runtime/fic_ffi_async.h by a program that reaches one; their node twins are runtime/fic_stdin.js (a chunk of the Console row
--   of Ficus.JsOverlay, emitted only when a read is reached). The wait is runtime/fic_loop.h (Ficus.Mono.Loop).
-- * readChunk and readAllBytes import elm/bytes: they are tagged `{-bytes-}` and left out when elm.json does not list it (as
--   FileSystem's, Ficus.Mono.FileSystem.taggedSource).
-- * IO-D4 item 4: a worker with an incoming `port input` gets the runner's stdin lines (runtime/fic_runner_input.h) when
--   FIC_PORTS_IN is not set.
-- * WASM: the reads are refused at `make` (an asynchronous extern task; WASI has no threads and the reactor parks on the host);
--   the runner's `port input` works on a WASI command (wasi-libc poll on fd 0).


import qualified Data.List as List

import Ficus.Mono.Embed (embedFiles)
import qualified Ficus.Mono.ExternAsync as ExternAsync
import qualified Ficus.Mono.FileSystem as FileSystem


consoleFull :: String
consoleFull = $(embedFiles [ "overlay/Console.fic" ])


-- | overlay/Console.fic for a project that lists elm/bytes (or not)
consoleSource :: Bool -> String
consoleSource bytes = FileSystem.taggedSource bytes True consoleFull


stdinRuntime :: String
stdinRuntime = $(embedFiles [ "runtime/fic_stdin.h" ])


stdinJsRuntime :: String
stdinJsRuntime = $(embedFiles [ "runtime/fic_stdin.js" ])


-- | the generated text reaches a read of Console (the prototype of its shim is in the body)
bodyUsesStdin :: String -> Bool
bodyUsesStdin body =
  any (\s -> ("extern int " ++ s ++ "(") `List.isInfixOf` body) [ "fic_io_read_line", "fic_io_read_chunk", "fic_io_read_all", "fic_io_read_all_bytes" ]


-- | IO-D4 item 4: the runner's `port input` (runtime/fic_runner_input.h), after runtime/fic_runner.h, only in a program that calls it
runnerInputRuntime :: String -> String
runnerInputRuntime body =
  if "fic_runner_input();" `List.isInfixOf` body then $(embedFiles [ "runtime/fic_runner_input.h" ]) ++ "\n" else ""


-- | IO-D4 item 4: the runner feeds stdin lines to an incoming port named `input`
runnerInputUsed :: [String] -> Bool
runnerInputUsed inPorts =
  "input" `elem` inPorts


-- | `make --target=wasm` of a program that reads stdin with Console: a refusal of its own (before ExternAsync's)
wasmRefusal :: String -> Maybe String
wasmRefusal body
  | bodyUsesStdin body && onlyStdin =
      Just ("-- CONSOLE READS ON WASM\n\nConsole.readLine, readChunk, readAll and readAllBytes are not supported with --target=wasm:"
            ++ " they wait for stdin without stopping the other processes, which needs the native event loop. Build for native C,"
            ++ " or for JavaScript (node).")
  | otherwise = ExternAsync.wasmRefusal body
  where
    onlyStdin = all (\l -> any (`List.isInfixOf` l) [ "fic_io_read_" ]) [ l | l <- lines body, "static const fic_ffia_desc " `List.isPrefixOf` l ]
