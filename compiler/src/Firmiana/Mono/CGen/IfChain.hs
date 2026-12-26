{-# OPTIONS_GHC -Wall #-}
-- | COMPAT-1: if/else chains that do not nest.
--
-- The tests of a `case` or of an `if` chain nest one level per branch (`} else {` then an indented `if`). For a long chain
-- that made the C text grow with the square of the branch count (indentation: 2,000 branches gave 16 MB, 8,000 took the
-- compiler past 4 GB), Clang refused 256 or more nested blocks ("bracket nesting level exceeded"), and Clang also overflows
-- its stack on a few thousand `else if` (its parser recurses on the else branch). So a chain longer than `nestLimit` is
-- written at one depth with no `else` at all:
--
-- * in tail position (`Exits`: every body ends in `return` or `continue`) the tests simply follow one another;
-- * elsewhere each body ends with `goto` to a label after the chain (`Joins`).
--
-- What a condition needs (a temporary, a call) is emitted right before its `if`, after the bodies of the branches before it,
-- exactly where the nested form evaluated it. Chains up to `nestLimit` branches keep the nested text.
module Firmiana.Mono.CGen.IfChain
  ( Ends(..)
  , chain
  , nestLimit
  )
  where


import Firmiana.Mono.CGen.Base (CG, emit, indented, fresh)


-- | how the bodies of a chain end
data Ends = Exits | Joins


-- | the longest chain written nested (the text of every shorter chain is unchanged)
nestLimit :: Int
nestLimit = 32


-- | `chain ends branches final`: each branch emits what its condition needs and returns the condition text and the
-- action that emits its body; `final` is the else part after the last branch.
chain :: Ends -> [CG (String, CG ())] -> CG () -> CG ()
chain ends branches final
  | length branches <= nestLimit = nested branches
  | otherwise =
      case ends of
        Exits ->
          do  mapM_ (\b -> do { (c, body) <- b; emit ("if (" ++ c ++ ") {"); indented body; emit "}" }) branches
              final
        Joins ->
          do  done <- fresh "chain_end"
              mapM_ (\b -> do { (c, body) <- b; emit ("if (" ++ c ++ ") {"); indented (body >> emit ("goto " ++ done ++ ";")); emit "}" }) branches
              final
              emit (done ++ ": ;")
  where
    nested :: [CG (String, CG ())] -> CG ()
    nested [] = final
    nested (b : bs) =
      do  (c, body) <- b
          emit ("if (" ++ c ++ ") {")
          indented body
          emit "} else {"
          indented (nested bs)
          emit "}"
