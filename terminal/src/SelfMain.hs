module SelfMain
  ( main
  )
  where

-- T5-E1: the main of the translated compiler (ficus-tools/t5: its `main` is the program, as Main's): every command but `repl`, `reactor` and `publish`.
-- The Haskell compiler does not call it.

import Prelude hiding (init)

import qualified System.Environment as Env
import qualified Text.PrettyPrint.ANSI.Leijen as P

import Commands (bump, diff, gui, init, install, intro, make, outro, run, test, versionCmd)
import qualified GuiCmd
import qualified Run
import qualified Terminal


main :: IO ()
main =
  do  args <- Env.getArgs
      case args of
        "gui" : rest -> GuiCmd.run (GuiCmd.parse rest)     -- as Main's: the host's own flags pass through
        _ ->
          do  -- as Main's: the arguments of `run` after `--` are the program's
              let (ours, progArgs) = case args of
                                       "run" : rest -> let (before, after) = Run.splitArgs rest in ("run" : before, after)
                                       _ -> (args, [])
              Terminal.app intro selfOutro [ init, make, run progArgs, test, versionCmd, install, diff, bump, gui ] ours


-- T5-E2: the list above is what this build has; the text says so
selfOutro :: P.Doc
selfOutro =
  P.vcat
    [ outro
    , P.text ""
    , P.fillSep $ map P.text $ words $
        "This build of the compiler does not have the commands repl, reactor and publish. They are in the compiler built from\
        \ the Haskell sources."
    ]
