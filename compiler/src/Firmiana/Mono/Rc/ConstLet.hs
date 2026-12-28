{-# OPTIONS_GHC -Wall #-}
{-# LANGUAGE PatternGuards #-}
module Firmiana.Mono.Rc.ConstLet
  ( constLet
  )
  where


-- INLINE-1 (docs/notes/INLINE-1.md, bench request 14): `let v = table in ..` where `table` is a value of the top level.
--
-- The program keeps a top level value alive as long as it runs, so a variable that only names one needs no count of its own. The inliner
-- makes such a variable of every constant argument (`Vector.get i table`), and the count went up and down at each use: twice for every
-- letter of `String.map lookUp text`.
--
-- The variable is then borrowed, like a captured variable: it is not in the environment of owned variables (Firmiana.Mono.Rc.Walk), so
-- what only reads it counts nothing and what consumes it takes a count there (`MOwn`). A variable that is consumed once has the count
-- that it had, at a later place; nothing sees a count of 1 that was 2 before, as the table's own count is always there.
-- Firmiana.Mono.RcCheck finds these variables by itself (a `let` of a bare top level value is a view that nothing can consume).
--
-- FIRMIANA_NO_CONSTLET=1 turns it off.


import qualified Data.Map.Strict as Map
import System.Environment (lookupEnv)
import System.IO.Unsafe (unsafePerformIO)

import Firmiana.Mono.Free (refClass)
import Firmiana.Mono.Ir


{-# NOINLINE constLetOn #-}
constLetOn :: Bool
constLetOn = unsafePerformIO (fmap (/= Just "1") (lookupEnv "FIRMIANA_NO_CONSTLET"))


-- | is it a top level value with a count, in the representation it is stored in?
constLet :: Map.Map CloneId MDef -> MExpr -> Bool
constLet clones v =
  constLetOn && refClass (mRep v) &&
  case mNode v of
    MGlobal c | Just d <- Map.lookup c clones -> mdKind d == Value && mdResult d == mRep v
    _ -> False
