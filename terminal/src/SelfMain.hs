module SelfMain
  ( main
  )
  where

-- T5-E1: the main of the translated compiler (ficus-tools/t5: its `main` is the program, as Main's): `make`, `init` and `version` only.
-- The Haskell compiler does not call it.

import Prelude hiding (init)

import qualified System.Environment as Env
import qualified Text.PrettyPrint.ANSI.Leijen as P

import Commands (init, intro, make, outro, versionCmd)
import qualified Terminal


main :: IO ()
main =
  do  args <- Env.getArgs
      Terminal.app intro selfOutro [ init, make, versionCmd ] args


-- T5-E2: the list above is what this build has; the text says so
selfOutro :: P.Doc
selfOutro =
  P.vcat
    [ outro
    , P.text ""
    , P.fillSep $ map P.text $ words $
        "This build of the compiler has the commands init, make and version only. The others (repl, reactor, run, test, gui,\
        \ install, bump, diff, publish) are in the compiler built from the Haskell sources."
    ]
