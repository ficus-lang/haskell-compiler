{-# OPTIONS_GHC -Wall #-}
{-# LANGUAGE PatternGuards #-}
module Firmiana.Mono.Rc
  ( rcProgram
  , rcProgramStats
  , rcProgramStatsWith
  , rcMutate
  , rcMutateSplit
  , rcMutateS6
  , rcMutateView
  , rcMutateUnpack
  , rcMutateConst
  , rcMutateDrop
  , rcMutateGrow
  , rcMutateGrowOwn
  , rcMutateTree
  , rcMutateIndex
  , rcMutateKeep
  , rcMutateLate
  , rcMutateToken
  , rcMutateTake
  , tokenCallProgram
  )
  where


-- Firmiana, stage (iv) slice S2: the Rc pass (docs/STAGE4-PLAN.md, section 3). Mono to Mono: it adds `MDup`, `MDrop` and `MOwn`
-- so that every reference is counted exactly once, Perceus style, with these conventions (v0: every parameter is owned):
--
--   * every expression yields an OWNED value: its consumer must consume the count (store it, pass it to an owned parameter,
--     return it, or drop it);
--   * an owned local variable is consumed by its last use (a "move", no instruction) and `dup`'d by every earlier use;
--   * a variable that is dead is dropped as early as possible: at the entry of the first expression that does not use it,
--     which is the start of a branch when it is dead only in that branch (this is what makes the result garbage free);
--   * a struct variable holds one count on each reference component and is dup'd and dropped as a whole (components are not
--     tracked separately yet);
--   * a pattern variable is a view into the scrutinee: when the branch uses it, it is dup'd at the start of the branch (so it is
--     owned like any other variable) and the scrutinee is dropped there when it is dead;
--   * kernel arguments are consumed (`o`) or borrowed (`b`) by the signature table (Firmiana.Mono.Kernel); a borrowed argument that is
--     not a variable is bound to a temporary that is dropped after the call, and an owned variable whose last use is a borrowed
--     argument is dropped after the call;
--   * the captured variables of a lifted function are passed by the caller and stay borrowed in the callee; a closure object takes
--     a count on each captured reference;
--   * `MOwn e` is for an expression that only *looks at* something that stays alive (a static object, a global value, a field of a
--     struct, an element of an array): it adds the count.
--
-- Evaluation order is the one the C generator uses (arguments left to right, `let` in order, `&&` and `||` lazy: they are
-- rewritten to `if` here, so that the pass sees that the second operand is conditional).
-- The independent checker of the result is Firmiana.Mono.RcCheck.
--
-- The code is in Firmiana.Mono.Rc.* (no cycles; a module imports only modules above it in this list):
--   * Base       the state and context of the pass, uses of variables and the switches;
--   * Reuse      late reuse and take calls;
--   * ConstLet   the variables that only name a top level value;
--   * Mutate     the deliberate faults that test Firmiana.Mono.RcCheck;
--   * MutateConst a count taken from a variable that has none (the same purpose);
--   * MutateDrop the owner of a lent view dropped before the call (the same purpose);
--   * Owners     what holds each variable at a place, for the faults of MutateGrow and MutateSplit;
--   * StrGrow    STR-4: the operands that `++` consumes; MutateGrow and MutateGrowOwn, its faults;
--   * Walk       the walk that inserts the counts (one mutually recursive group);
--   * Top        the pass over a program and its definitions;
--   * TokenCall  REUSE-2 2f, after the pass: a reuse token goes to the callee that builds the node.


import Firmiana.Mono.Rc.Mutate (rcMutate, rcMutateS6, rcMutateView, rcMutateUnpack)
import Firmiana.Mono.Rc.MutateConst (rcMutateConst)
import Firmiana.Mono.Rc.MutateDrop (rcMutateDrop)
import Firmiana.Mono.Rc.MutateGrow (rcMutateGrow)
import Firmiana.Mono.Rc.MutateGrowOwn (rcMutateGrowOwn)
import Firmiana.Mono.Rc.MutateIndex (rcMutateIndex)
import Firmiana.Mono.Rc.MutateKeep (rcMutateKeep)
import Firmiana.Mono.Rc.MutateLate (rcMutateLate)
import Firmiana.Mono.Rc.MutateSplit (rcMutateSplit)
import Firmiana.Mono.Rc.MutateTake (rcMutateTake)
import Firmiana.Mono.Rc.MutateToken (rcMutateToken)
import Firmiana.Mono.Rc.MutateTree (rcMutateTree)
import Firmiana.Mono.Rc.TokenCall (tokenCallProgram)
import Firmiana.Mono.Rc.Top (rcProgram, rcProgramStats, rcProgramStatsWith)
