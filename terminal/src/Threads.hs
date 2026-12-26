module Threads
  ( noteC
  , noteJs
  )
  where

-- T1c-4 (docs/T1C-REFRESH.md sections 5 and 7): a program that reaches Concurrent.spawn runs its processes on worker threads in a
-- native build by gcc or clang (Firmiana.Mono.MtSelect). JavaScript and WASM have no threads for it, and tcc has no thread local storage:
-- there the same program runs on one thread, in the order of runtime/fmn_conc.js, with the same results. The compiler says so, in one
-- line on stderr; nothing is refused.

import qualified Data.ByteString.Char8 as BS
import qualified System.FilePath as FP

import qualified Firmiana.Mono.Ir as Mono
import qualified Firmiana.Mono.MtSelect as MtSelect
import qualified Native
import qualified Reporting


-- | after a C build: `wasm`, or else an executable made by the compiler of --cc (no executable: the C is for any compiler)
noteC :: Reporting.Style -> Bool -> Maybe String -> Bool -> Mono.MProgram -> IO ()
noteC style wasm ccFlag exe program
  | not (MtSelect.spawnReachable program) = return ()
  | wasm = say style "WebAssembly"
  | exe =
      do  (prog, more, _) <- Native.resolve ccFlag
          if any isTcc (prog : more) then say style "a program compiled by tcc" else return ()
  | otherwise = return ()
  where
    isTcc word = FP.takeBaseName word == "tcc"


-- | after a JavaScript build: the file `target` defines the kernel of both spawns (Generate.JavaScript emits what main reaches)
noteJs :: Reporting.Style -> FilePath -> IO ()
noteJs style target =
  do  text <- BS.readFile target
      if BS.isInfixOf (BS.pack " = _FmnConc_spawnRaw;") text then say style "JavaScript" else return ()


say :: Reporting.Style -> String -> IO ()
say style what =
  Reporting.note style ("Note: this program uses Concurrent.spawn. There are no worker threads in " ++ what ++ ", so all its processes run on one thread.")
