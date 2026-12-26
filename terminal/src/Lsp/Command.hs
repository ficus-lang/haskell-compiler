module Lsp.Command
  ( lsp
  )
  where

-- L5 (docs/notes/L5.md): the `lsp` command, in both compilers (Main and SelfMain); it was in Main alone until L5.

import Terminal
import Commands (reflow)

import qualified Lsp.Server as Server


lsp :: Terminal.Command
lsp =
  let
    details =
      "The `lsp` command is the language server of Firmiana, for editors: it speaks the Language Server Protocol on standard\
      \ input and output. It reports the errors of a project when a file is opened or saved, and the declarations of a file."

    example =
      reflow "An editor starts it: fmn lsp"
  in
  Terminal.command "lsp" Uncommon details example noArgs
    (flags Server.Flags |-- onOff "stdio" "Standard input and output; this is the only transport.")
    Server.run
