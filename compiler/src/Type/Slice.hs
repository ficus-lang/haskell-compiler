-- Firmiana (T5-SO): work that hands back control now and then, so that its caller's stack stays shallow.
--
-- The unifier is written with continuations: each step calls the rest of the work from inside itself.  GHC keeps such a
-- chain on the heap.  The self-hosted compiler keeps it on the C stack (the store monad's bind is not a C tail call),
-- about 1 KB a step, and a runaway unification overflowed it long before its step budget.  Now and then a step returns
-- the rest of the work instead of doing it (`Pause`), and `finish` runs it from the top.  The order of the work does not
-- change, so neither does the result.
module Type.Slice
  ( Step(..)
  , sliceEnds
  , finish
  )
  where


import Type.Type (Check)


data Step answer
  = Done answer
  | Pause (Check (Step answer))


-- whether the step with this number is the last of its slice: 1000 steps are about 1 MB of C stack, and the longest
-- work there is (2000000 steps) makes 2000 slices, each a few frames of `finish`
sliceEnds :: Int -> Bool
sliceEnds steps =
  rem steps 1000 == 0


finish :: Check (Step answer) -> Check answer
finish work =
  do  step <- work
      case step of
        Done answer ->
          return answer

        Pause rest ->
          finish rest
