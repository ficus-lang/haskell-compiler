-- Firmiana (STACK-1, docs/notes/STACK-1.md): a recursion whose recursive call comes between two parts of the work, run as a
-- loop with an explicit work stack.
--
-- The solver's `let` (`CLet ... subCon`) does some work, solves `subCon`, and then does more work.  A module's top level
-- definitions are such a chain, one `let` in the next, so the recursion is as deep as the module is long.  GHC keeps it on
-- the heap.  The self-hosted compiler keeps it on the C stack: every bind of the `do` block keeps its frame until the block
-- ends (the store monad's bind is not a C tail call, and WASM has none), about 14 frames a definition.
--
-- Here a step either goes down (`Descend`: the next input, and what to do with the output of the rest afterwards) or ends
-- (`Finish`).  `run` goes down in Type.Store.loop (a loop in Firmiana), keeping the work for afterwards in a list, then does
-- it, the innermost first, with `foldM` (also a loop).  The store operations are those of the recursion, in the same
-- order, so the result is the same.
module Type.Spine
  ( Step(..)
  , run
  )
  where


import Control.Monad (foldM)

import qualified Type.Store as Store
import Type.Type (Check)


data Step input output
  = Descend input (output -> Check output)
  | Finish output


run :: (input -> Check (Step input output)) -> input -> Check output
run step input =
  do  (output, after) <- Store.loop (down step) (input, [])
      foldM (\value rest -> rest value) output after


down :: (input -> Check (Step input output)) -> (input, [output -> Check output]) -> Check (Either (input, [output -> Check output]) (output, [output -> Check output]))
down step (input, after) =
  do  next <- step input
      case next of
        Descend inner rest ->
          return (Left (inner, rest : after))

        Finish output ->
          return (Right (output, after))
