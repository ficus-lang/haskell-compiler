module SelfMain
  ( main
  )
  where

-- T5-E1: the main of the translated compiler (firmiana-tools/t5: its `main` is the program, as Main's): every command but `publish` (WIN-D4b1: `repl` evaluates in a child of this program, the hidden command `__repl-eval`; WIN-D4b3: `reactor` compiles each page in one, `__reactor-page`; PG-3: `playground` each compile, `__playground-compile`; L5: `lsp` each check, `__lsp-check`).
-- The Haskell compiler does not call it.

import Prelude hiding (init)

import qualified System.Environment as Env
import qualified Text.PrettyPrint.ANSI.Leijen as P

import Commands (bump, diff, gui, init, install, intro, make, outro, playground, reactor, repl, run, test, versionCmd)
import qualified Develop
import qualified GuiCmd
import Lsp.Command (lsp)
import qualified Lsp.Server as LspServer
import qualified Playground
import qualified ReplEval
import qualified Run
import qualified Terminal


main :: IO ()
main =
  do  args <- Env.getArgs
      case args of
        "gui" : rest -> GuiCmd.run (GuiCmd.parse rest)     -- as Main's: the host's own flags pass through
        ["help", "gui"] -> GuiCmd.run (GuiCmd.parse ["--help"])     -- PG-3: `help gui` is `gui --help`, which GuiCmd answers
        "__repl-eval" : rest -> ReplEval.child rest        -- one input of `repl`, in a process of its own
        "__reactor-page" : rest -> Develop.child rest      -- one page of `reactor`, in a process of its own
        "__playground-compile" : rest -> Playground.child (commands []) rest     -- PG-3: one compile of `playground`, memory limited
        "__lsp-check" : rest -> LspServer.child rest       -- L5: one check of `lsp`, in a process of its own
        _ ->
          do  -- as Main's: the arguments of `run` after `--` are the program's
              let (ours, progArgs) = case args of
                                       "run" : rest -> let (before, after) = Run.splitArgs rest in ("run" : before, after)
                                       _ -> (args, [])
              commands progArgs ours


commands :: [String] -> [String] -> IO ()
commands progArgs =
  Terminal.app intro selfOutro [ repl, init, reactor, playground, make, run progArgs, test, versionCmd, install, diff, bump, gui, lsp ]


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
