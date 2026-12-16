module SelfMain
  ( main
  )
  where

-- T5-E1: the main of the translated compiler (ficus-tools/t5: its `main` is the program, as Main's): `make`, `init`, `run`, `test` and `version` only.
-- The Haskell compiler does not call it.

import Prelude hiding (init)

import qualified System.Environment as Env
import qualified Text.PrettyPrint.ANSI.Leijen as P

import Commands (init, intro, make, outro, run, test, versionCmd)
import qualified Run
import qualified Terminal


main :: IO ()
main =
  do  args <- Env.getArgs
      -- as Main's: the arguments of `run` after `--` are the program's
      let (ours, progArgs) = case args of
                               "run" : rest -> let (before, after) = Run.splitArgs rest in ("run" : before, after)
                               _ -> (args, [])
      Terminal.app intro selfOutro [ init, make, run progArgs, test, versionCmd ] ours


-- T5-E2: the list above is what this build has; the text says so
selfOutro :: P.Doc
selfOutro =
  P.vcat
    [ outro
    , P.text ""
    , P.fillSep $ map P.text $ words $
        "This build of the compiler has the commands init, make, run, test and version only. The others (repl, reactor, gui,\
        \ install, bump, diff, publish) are in the compiler built from the Haskell sources."
    ]
