{-# OPTIONS_GHC -Wall #-}
{-# LANGUAGE PatternGuards #-}
module Firmiana.Mono.BorrowGrow
  ( growOwned
  )
  where


-- STR-4, slice 3 (docs/notes/STR-4.md): the String parameters that a function's result appends to, or prepends to:
--
--   \x acc -> acc ++ x            acc
--   wrap s = "(" ++ s ++ ")"      s
--   concat strings = join "" strings      strings
--
-- Such a parameter is a CANDIDATE for ownership: Firmiana.Mono.Borrow owns it when some call passes a value that dies there
-- (Firmiana.Mono.BorrowCalls, as for the reuse candidates). Then `++` finds an operand that dies in it (Firmiana.Mono.Rc.StrGrow), and the
-- accumulator of a fold grows in place. Without the rule `++` only looks at the parameter, it stays borrowed, and each step copies the text.
-- Where every caller keeps the string the parameter stays borrowed and nothing changes.
--
-- Only an operand of a `++`, or the list of a `String.join`, in a tail position of the body counts; also an operand of a `++` that is itself
-- such an operand (`"(" ++ (s ++ ")")`). A parameter that the same `++` reads in its other operand is left alone: its text would have two
-- owners at the append and be copied anyway. What the elements of a list literal are is no question: the list owns them.
--
-- The rule only proposes; the counts follow from the signatures (`mdOwn`), so a wrong answer here costs counts and is never unsound.
-- Switch: `FIRMIANA_NO_STRGROW_PARAMS=1` (Firmiana.Mono.StrAppend; also off with `FIRMIANA_NO_STRGROW=1`).


import qualified Data.Map.Strict as Map
import qualified Data.Set as Set
import Firmiana.Mono.Class
import Firmiana.Mono.Free
import Firmiana.Mono.Ir
import Firmiana.Mono.StrAppend (isStrAppend, isStrJoin, strGrowParamsOn)


-- | `caps`: the captured variables of the clones
growOwned :: Map.Map CloneId [(String, Class)] -> MDef -> Set.Set String
growOwned caps d =
  case mdBody d of
    Just body | strGrowParamsOn, not (Set.null params) -> result params body
    _ -> Set.empty
  where
    params = Set.fromList [ n | (n, CRef) <- mdParams d ]
    -- `open`: the parameters that no variable of the body hides
    result open e =
      case mNode e of
        MIf bs f -> Set.unions (result open f : map (result open . snd) bs)
        MCase _ bs -> Set.unions [ result (foldr (Set.delete . fst) open (patBinders p)) b | (p, b) <- bs ]
        MLetVal n _ b -> result (Set.delete n open) b
        MSeq _ b -> result open b
        MCall h [a, b] | MKernel name key <- mNode h -> grown open name key a b
        _ -> Set.empty
    grown open name key a b
      | isStrAppend name key = Set.union (operand open b a) (operand open a b)
      | isStrJoin name, MLocal n <- mNode b, Set.member n open, not (reads n a) = Set.singleton n
      | otherwise = Set.empty
    operand open other x =
      case mNode x of
        MLocal n | Set.member n open, not (reads n other) -> Set.singleton n
        MCall h [a, b] | MKernel name key <- mNode h, isStrAppend name key -> Set.filter (not . (`reads` other)) (grown open name key a b)
        _ -> Set.empty
    reads n e = Map.member n (freeVars caps e)
