module SelfMain
  ( main
  )
  where

-- T5-E1: the main of the translated compiler (ficus-tools/t5: its `main` is the program, as Main's): every command but `publish` (WIN-D4b1: `repl` evaluates in a child of this program, the hidden command `__repl-eval`; WIN-D4b3: `reactor` compiles each page in one, `__reactor-page`).
-- The Haskell compiler does not call it.

import Prelude hiding (init)

import qualified System.Environment as Env
import qualified Text.PrettyPrint.ANSI.Leijen as P

import Commands (bump, diff, gui, init, install, intro, make, outro, reactor, repl, run, test, versionCmd)
import qualified Develop
import qualified GuiCmd
import qualified ReplEval
import qualified Run
import qualified Terminal


main :: IO ()
main =
  do  args <- Env.getArgs
      case args of
        "gui" : rest -> GuiCmd.run (GuiCmd.parse rest)     -- as Main's: the host's own flags pass through
        "__repl-eval" : rest -> ReplEval.child rest        -- one input of `repl`, in a process of its own
        "__reactor-page" : rest -> Develop.child rest      -- one page of `reactor`, in a process of its own
        _ ->
          do  -- as Main's: the arguments of `run` after `--` are the program's
              let (ours, progArgs) = case args of
                                       "run" : rest -> let (before, after) = Run.splitArgs rest in ("run" : before, after)
                                       _ -> (args, [])
              Terminal.app intro selfOutro [ repl, init, reactor, make, run progArgs, test, versionCmd, install, diff, bump, gui ] ours


-- T5-E2: the list above is what this build has; the text says so
selfOutro :: P.Doc
selfOutro =
  P.vcat
    [ outro
    , P.text ""
    , P.fillSep $ map P.text $ words $
        "This build of the compiler does not have the command publish. It is in the compiler built from\
        \ the Haskell sources."
    ]
