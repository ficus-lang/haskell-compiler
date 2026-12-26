{-# OPTIONS_GHC -Wall #-}
{-# LANGUAGE PatternGuards #-}
module Firmiana.Mono.CGen
  ( generate
  , generateWith
  , generateFor
  )
  where


-- Firmiana, stage (iii) slice 1b: Lower (minimal subset) and Generate.C in one step: a Mono program to a
-- C99 file (`elm make x.fmn --output=x.c`).
--
--   * every clone is a C function (values: a global and an initialiser, run by `fmn_init` in program order);
--   * lifted local functions get the variables they use from their owner as leading parameters;
--   * a self tail call is a loop (`for (;;) ... continue`), as Elm guarantees;
--   * expressions with statements (if, let, sequence) are emitted as statements into temporaries; arguments
--     that are not atoms are bound to temporaries in order, because C leaves the order of evaluation open
--     and Elm's is left to right;
--   * `Platform.worker`: `main` must be `Platform.worker { init = ... }`; C `main` runs `fmn_init`, then
--     the init function, and ignores the result (commands are ignored, STAGE3-PLAN R9);
--   * without `--rc` there is no dup/drop (the output of the first slices, the oracle of stage iv). With it (gRc) the program
--     comes from Firmiana.Mono.Rc: `MDup`/`MDrop`/`MOwn` become the counts, every expression yields an owned value, and the
--     places where the generator itself makes or consumes values (objects, struct boxes, closures) follow the same convention.
--
-- The code is in Firmiana.Mono.CGen.* (no cycles; a module imports only modules above it in this list):
--   * Base           State, the per program Info, line output, errors, fresh names and the helper registry;
--   * CText          names and C text helpers: C names, literals, strings, constants, word codes;
--   * Structs        types and struct layout: which structs and objects a program needs, and their definitions;
--   * Values         values and ownership: boxing, dup and drop, allocation and its site counters, fields of objects;
--   * VectorHelpers  the support of the JsArray and Vector kernels: element layout and storage, the checked update, sort modes, kernel values;
--   * Compare        `==`, `compare` and `hash` at exact types;
--   * Pattern        pattern matching;
--   * Closures       closures (runtime/fmn_closure.h);
--   * Ports          the converters of ports;
--   * Helpers        generated helper functions (equality, comparison, append, sorts, show, ports);
--   * Expr           expressions, statements, case, calls and kernel calls (one mutually recursive group);
--   * Functions      the C functions of clones and values;
--   * Entry          program shapes and main: worker, stepper, browser, ports, the manager table;
--   * Program        program assembly: the C file of a Mono program.


import Firmiana.Mono.CGen.Program (generate, generateWith, generateFor)
