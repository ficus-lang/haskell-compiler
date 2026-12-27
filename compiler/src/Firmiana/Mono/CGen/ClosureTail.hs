{-# OPTIONS_GHC -Wall #-}
module Firmiana.Mono.CGen.ClosureTail
  ( testedReturn
  )
  where


-- CLO-FIX1 (docs/notes/CLO-REVIEW.md, finding 2): the tested call of CGen.ClosureRet where its result is the result of the function.
--
--   if (c->rsig == N) { return ((T (*)(..))c->fnr)(f, a0, ..); }   return the way of before;
--
-- ClosureRet.testedCall puts the struct in a variable, which is copied to the caller's place after the call: for a struct of more than 16
-- bytes the C compiler cannot make a jump of such a call, so continuation passing needed stack at every step. A call that consumes the
-- function value returns `ownr` directly when nobody else holds the closure (the entry frees it). Else the closure is dropped after the
-- call, which stays as it was: a closure that something else holds too, and one without an `ownr` (it captures nothing, or has no twin).


import Control.Monad.State.Strict (gets)

import Firmiana.Mono.Class
import Firmiana.Mono.Layout (classType)
import qualified Firmiana.Mono.MtMode as MtMode

import Firmiana.Mono.CGen.Base (G(..), CG, emit, indented, fresh)
import Firmiana.Mono.CGen.ClosureRet (entryCall)


-- | the arguments of ClosureRet.testedCall; the statements return when the closure has the typed entry, and the text is what to return else
testedReturn :: Bool -> Class -> Int -> String -> [String] -> CG String -> CG String
testedReturn own cls sig h ws fallback =
  do  mt <- gets gMt
      c <- fresh "cc"
      emit ("const fmn_code *" ++ c ++ " = FMN_CLO(" ++ h ++ ")->code;")
      emit ("if (" ++ c ++ "->rsig == " ++ show sig ++ "u) {")
      indented $
        if own
          then
            do  r <- fresh "cr"
                emit ("if (" ++ h ++ "->tag == FMN_TAG_CLOSURE && " ++ MtMode.rcIsOne mt h ++ " && " ++ c ++ "->ownr != 0) return " ++ entryCall cls c "ownr" h ws ++ ";")
                emit (classType cls ++ " " ++ r ++ " = " ++ entryCall cls c "fnr" h ws ++ ";")
                emit ("fmn_drop(" ++ h ++ ");")
                emit ("return " ++ r ++ ";")
          else emit ("return " ++ entryCall cls c "fnr" h ws ++ ";")
      emit "}"
      fallback
