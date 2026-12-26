{-# OPTIONS_GHC -Wall #-}
module AST.ExternTask
  ( sourceBody
  , asyncBody
  , taskSymbolOf
  , asyncMark
  )
  where


-- Firmiana (FFI-e1, docs/FFI-DESIGN.md FFI-D6): an `extern task` declaration of a `.fmn` module
--
--     extern task "fmn_fs_size" fileSize : String -> Task Int Int
--
-- is parsed (Parse.Extern) as `fileSize : String -> Task Int Int; fileSize = Elm.Kernel.FmnExtern.#!fmn_fs_size`: the body of a pure
-- extern (AST.Extern) with a `!` before the symbol. The canonicalizer and the type checker treat it as every extern body (the type
-- comes from the annotation); the C generator calls the symbol when the task runs, as a step of the process (Firmiana.Mono.ExternTask),
-- and the JavaScript backend refuses it as it refuses a pure extern (AST.Extern.symbolOf gives the symbol of both).


import qualified AST.Extern as Extern
import qualified AST.Prim.Module as Module
import qualified AST.Prim.Name as N
import qualified AST.Source as Src
import qualified Reporting.Annotation as A
import qualified String as S


-- | the body of the definition of an extern task with the given C symbol
sourceBody :: A.Region -> String -> Src.Expr
sourceBody region sym =
  Extern.sourceBody region ('!' : sym)


-- | FFI-e2: the body of the definition of an asynchronous extern task (`extern task async`): the symbol after `!?`. The kernel id and
-- the symbol that Firmiana.Mono.ExternTask sees keep the `?` (`asyncMark`); Firmiana.Mono.ExternAsync writes the C of the asynchronous form
asyncBody :: A.Region -> String -> Src.Expr
asyncBody region sym =
  Extern.sourceBody region ('!' : asyncMark : sym)


asyncMark :: Char
asyncMark = '?'


-- | the C symbol of a kernel reference that is the body of an extern task
taskSymbolOf :: Module.Kernel -> N.Name -> Maybe String
taskSymbolOf home n =
  case N.toChars n of
    '#' : '!' : sym | S.toChars (Module.kernelToString home) == Extern.kernelHome -> Just sym
    _ -> Nothing
