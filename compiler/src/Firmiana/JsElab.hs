{-# OPTIONS_GHC -Wall #-}
{-# LANGUAGE PatternGuards #-}
-- | JS-d1 (docs/JS-FEATURES-DESIGN.md sections 2, 4 and 8): elaboration for the JavaScript output.
--
-- The C specializer picks a member by the exact type of each use.  The JavaScript generator has no types, so for a
-- module that the JavaScript output would refuse today (a node of `Nitpick.Constraints.constrainedNodes`, or a use of a
-- constrained function of another module) the same choice is written into the canonical module before `Optimize`:
--
--   * rule 1: a constrained function used at a known type head `T` gets its hidden arguments, `T$$m` for a custom
--     (or sized) type, the definition of elm/core for a built-in type (`sum [ Money 1 ]` is `sum Money$$zero Money$$add [..]`);
--   * rule 4: an operator or `Basics` function at a type with members is the member: `a + b` at `Word8` is
--     `Word8$$add a b` (the JavaScript kernel, Firmiana.JsOverlay), `a < b` at `Money` is `Money$$compare a b == LT`
--     (the definitions `fmnLt` .. `fmnGe` of the C overlay).
--
-- JS-d2 adds (section 2, rules 2 and 3; section 8, risks 1 and 2):
--
--   * rule 2: inside a constrained definition, a use at one of its own type variables passes the definition's hidden
--     parameter (`a$has$m as local`: the local), through any number of nested constrained calls;
--   * rule 3: a member with requirements of its own (`show : Tree a -> String where a has show`) is passed as the member
--     applied to the members it requires (`Tree$$show Money$$show`); a closure with no local in it is a constant, hoisted to a
--     top level definition `jsd$hoistN` of the module (made once);
--   * `max`, `min` and `clamp` at a type with `compare` are Elm's definitions with the member (`if compare x y == GT ...`);
--     an Int literal at a custom type is its `fromInt`, at a sized type the value (Float32 beyond 2^24: `Float32.fromInt`),
--     a Float literal at Float32 `Float32.fromFloat`, at a custom type its `fromFloat`, as the C specializer makes them;
--   * risk 2: a let definition generalized over `number`/`comparable`/`appendable` whose uses all give it the same instance
--     is elaborated at that instance (a use at a variable of the enclosing definition gets that definition's parameter);
--     uses at different instances stay refused;
--   * risk 1: `memberAt` and the C specializer's `memberRef` write their choices to the trace of Firmiana.ResolveTrace.
--
-- JS-d3 adds (section 2, rule 5; scope items of the slice):
--
--   * rule 5: a selector (a bare attached function name, A5b) is the member of its subject's type at the use; a top level
--     definition whose requirements were inferred (A5a) gets hidden parameters on JavaScript in the order of its scheme
--     (elabTop), so its uses pass them as for a written `where`; a scheme variable only a requirement has is decided by
--     the member of the subject's type (`determined`, as Spec.determinedByMembers);
--   * scope 4: a let definition whose generic elaboration leaves a use unresolved is copied once per instance (letCopies);
--   * scope 2: `compare` (and `<` .. `>=`, `max` ..) on lists and tuples of types with `compare` (compareFn), `List.sort`
--     and `List.sortBy` as `List.sortWith` with the member;
--   * scope 5: `==` and `/=` at a type with its own `eq` are the member, inside lists, tuples, records, Maybe, Array, Set
--     and Dict values a comparison that calls it (eqFn); `==` at a type variable is a fact for the whole-program check of
--     Firmiana.JsEqCheck (Generate), as are the uses that give a function's variable a type with `eq`;
--   * packages are elaborated too (Details), and `allowed` reads the package graph.
--
-- What stays refused: a `number`/`comparable`/`appendable` variable at a custom type (Elm's kernels, `Dict` keys), a custom
-- type without `eq` that holds one with it, a type with `eq` reaching a polymorphic `==` (slice JS-e): a refusal marker
-- `$jsRefuse$text` that says why, or the `$customOperators` marker.
-- The canonical module of the build (interface, docs, the C output) is not changed; only the objects are.
--
-- A module that went through here carries the stamp node `$jsElab2` (JS-d3: `$jsElab1` before inferred definitions took
-- hidden parameters).  `allowed` lets the JavaScript output call a constrained definition only when its module and every
-- module that refers to it have the stamp, so an object file written by an older compiler (no stamp, or the old one:
-- calls without the hidden arguments) is refused, never run (risk 6).
module Firmiana.JsElab
  ( needed
  , Result(..)
  , elaborate
  , stamp
  , isRefusal
  , refusalText
  , allowed
  , unionsOf
  , stampName
  )
  where


--
-- The code is in Firmiana.JsElab.* (no cycles; a module imports only modules above it in this list):
--   * Needs      what a part needs to be elaborated without trouble, the choices of let definitions (LET-TIME);
--   * Base       the state of the elaboration, refusals, fresh names, requests and small expression builders;
--   * Types      types of nodes, predicates on types, superclass bindings and pattern names;
--   * Stamp      the stamp node of an elaborated module and which calls the JavaScript output allows;
--   * When       whether a module needs elaboration;
--   * Facts      the facts for the whole program check of Firmiana.JsEqCheck;
--   * Let        let definitions: instances, uses and renaming;
--   * Members    the choice of a member at a type, hidden arguments, equality and comparison;
--   * Literals   literals at custom and sized types;
--   * Operators  operators and Basics functions at types with members;
--   * LetChoice  a let definition as it is or as one copy per instance (LET-TIME);
--   * Expr       the walk over expressions and definitions (one mutually recursive group);
--   * Decls      the declarations of a module.


import Firmiana.JsElab.Base (Result(..))
import Firmiana.JsElab.Types (unionsOf)
import Firmiana.JsElab.Stamp (stampName, stamp, isRefusal, refusalText, allowed)
import Firmiana.JsElab.When (needed)
import Firmiana.JsElab.Decls (elaborate)
