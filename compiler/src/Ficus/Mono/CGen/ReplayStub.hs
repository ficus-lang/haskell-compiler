-- | COMPAT-FIX1 (1): the empty event loop of a browser program without effect managers.
--
-- Ficus.Mono.CGen.Entry emits `stubLine` for a browser program with no effect manager: an empty `fic_sched_run` that the WASM
-- reactor parks in (runtime/fic_wasm_reactor.c) and that replays the recorded events natively. A program that still gets the
-- scheduler (runtime/fic_sched.h, say through elm/file's `File.decoder` in a `Browser.sandbox`) already has a `fic_sched_run`,
-- whose replay patch (Ficus.Mono.BrowserFx.patchReplay) does the same and more; two definitions do not compile. `dropStub`
-- takes the line out of such a program only, so the C of every other program is unchanged.
module Ficus.Mono.CGen.ReplayStub
  ( stubLine
  , dropStub
  ) where


import Ficus.Mono.CGen.Pieces (Piece(..))


stubLine :: String
stubLine = "static void fic_sched_run(void) { fic_browser_replay(); }     /* DOM-c: the reactor parks here; natively the test replay */"


-- | The C without the stub line, when the scheduler is in the program (the first argument). The line is among those that stay lines
-- (Ficus.Mono.CGen.Base.loosely: everything after the initialiser)
dropStub :: Bool -> [Piece] -> [Piece]
dropStub usesSched body =
  if usesSched then filter (not . isStub) body else body
  where
    isStub p = case p of { Loose l -> l == stubLine; Packed _ _ -> False }
