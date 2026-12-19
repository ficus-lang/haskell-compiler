{-# LANGUAGE OverloadedStrings #-}
module Main
  ( main
  )
  where


import Prelude hiding (init)
import qualified System.Environment as Env

import Terminal

import Commands (bump, diff, gui, init, install, intro, make, outro, playground, reactor, reflow, repl, run, stack, test, versionCmd)     -- T5-E1: the commands that the translated compiler has too

import qualified GuiCmd
import qualified Playground
import qualified Lsp.Server as Server
import qualified Publish
import qualified Run



-- MAIN


main :: IO ()
main =
  -- DX0: the arguments of `run` after `--` are the program's, not ours
  do  argStrings <- Env.getArgs
      case argStrings of
        "gui" : rest -> GuiCmd.run (GuiCmd.parse rest)     -- G1: before Terminal, the host's own flags pass through
        ["help", "gui"] -> GuiCmd.run (GuiCmd.parse ["--help"])     -- PG-3: `help gui` is `gui --help`, which GuiCmd answers
        "__lsp-check" : rest -> Server.child rest          -- L1: one check of `lsp`, in a process of its own
        "__playground-compile" : rest -> Playground.child (commands []) rest     -- PG-3: one compile of `playground`, memory limited
        _ ->
          do  let (ours, progArgs) = case argStrings of
                                       "run" : rest -> let (before, after) = Run.splitArgs rest in ("run" : before, after)
                                       _ -> (argStrings, [])
              commands progArgs ours


commands :: [String] -> [String] -> IO ()
commands progArgs =
  Terminal.app intro outro
    [ repl
    , init
    , versionCmd
    , reactor
    , playground
    , make
    , run progArgs
    , test
    , gui
    , install
    , bump
    , diff
    , publish
    , lsp
    ]


-- LSP (not in Commands: the translated compiler has no language server until L5)


lsp :: Terminal.Command
lsp =
  let
    details =
      "The `lsp` command is the language server of Ficus, for editors: it speaks the Language Server Protocol on standard\
      \ input and output. It reports the errors of a project when a file is opened or saved, and the declarations of a file."

    example =
      reflow "An editor starts it: ficus lsp"
  in
  Terminal.command "lsp" Uncommon details example noArgs
    (flags Server.Flags |-- onOff "stdio" "Standard input and output; this is the only transport.")
    Server.run


-- PUBLISH


publish :: Terminal.Command
publish =
  let
    details =
      "The `publish` command publishes your package on <https://package.elm-lang.org>\
      \ so that anyone in the Ficus community can use it."

    example =
      stack
        [ reflow
            "Think hard if you are ready to publish NEW packages though!"
        , reflow
            "Part of what makes Ficus great is the packages ecosystem. The fact that\
            \ there is usually one option (usually very well done) makes it way\
            \ easier to pick packages and become productive. So having a million\
            \ packages would be a failure in Elm. We do not need twenty of\
            \ everything, all coded in a single weekend."
        , reflow
            "So as community members gain wisdom through experience, we want\
            \ them to share that through thoughtful API design and excellent\
            \ documentation. It is more about sharing ideas and insights than\
            \ just sharing code! The first step may be asking for advice from\
            \ people you respect, or in community forums. The second step may\
            \ be using it at work to see if it is as nice as you think. Maybe\
            \ it ends up as an experiment on GitHub only. Point is, try to be\
            \ respectful of the community and package ecosystem!"
        , reflow
            "Check out <https://package.elm-lang.org/help/design-guidelines> for guidance on how to create great packages!"
        ]
  in
  Terminal.command "publish" Uncommon details example noArgs noFlags Publish.run
