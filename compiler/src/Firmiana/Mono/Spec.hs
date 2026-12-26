{-# OPTIONS_GHC -Wall #-}
{-# LANGUAGE PatternGuards #-}
module Firmiana.Mono.Spec
  ( specialize
  , keyLimit
  , limitMessage
  , classOfM
  , boxed
  )
  where


-- Firmiana, stage (iii) slice 1: the specializer (docs/STAGE3-PLAN.md sections 1 to 3).
--
-- Starting from `main`, a work list of clones (definition, key) is processed. The body of a clone is
-- walked with the Canonical tree and the recorded types of its module; at every use of a name the
-- scheme of the callee is matched against the type at the use (`matchT`, the substitution of the dump),
-- composed with the environment of the current clone, and turned into a key for the callee:
--
--   number, comparable, compappend, equatable / printed (marks)  -> the exact type (ByType)
--   appendable                                                    -> string or list of an element class (ByApp)
--   any other                                                     -> the class of the instance (ByClass)
--   row (also a custom type's row parameter: RP5)                 -> the layout of the use's fields (ByLayout)
--
-- Local functions are lifted: each (definition, owner clone, key) is a clone of its own; the captured
-- variables are found by `Generate.C`. Kernel callees (Firmiana.Mono.Kernel) stay `MKernel`.
-- Supported in this slice: the monomorphic subset of fib, `Platform.worker` with its `init` lambda,
-- `Debug.log`, number clones, local functions and self recursion. Anything else is reported by name.
--
-- The code is in Firmiana.Mono.Spec.* (no cycles; a module imports only modules above it in this list):
--   * Growth     the bound on instances that grow (an unbounded specialization);
--   * Base       the state of the specializer: environments, clone keys, errors, fresh names and limits;
--   * Types      types of nodes, uses and patterns, and their value classes;
--   * Keys       clone keys and clone requests;
--   * Inference  requirements decided by selectors and members;
--   * Externs    checks of extern declarations;
--   * Members    members: the choice of a member at a use, built-in, container and derived members;
--   * Resolve    resolution of a name to what it refers to, partial application and lambda names;
--   * Expr       the walk over expressions and patterns that specializes a clone (one mutually recursive group);
--   * Phases     the worker and effect manager phases;
--   * Main       the entry point `specialize` and the unfolding of program shapes of `main`.


import Firmiana.Mono.Spec.Growth (keyLimit, limitMessage)
import Firmiana.Mono.Spec.Types (classOfM, boxed)
import Firmiana.Mono.Spec.Main (specialize)
