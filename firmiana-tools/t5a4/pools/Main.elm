module Main exposing (v)

-- POOLS: a valid program that Elm 0.19.3 rejects (TYPE MISMATCH) at exactly this depth of nested definitions: the solver
-- outgrows its 8 pools in the innermost `let`, and what Elm registers in the longer copy is lost to the outer ones, so `f`
-- is not generalized. One definition more or fewer and it is accepted. Here the pools grow in place (docs/notes/T5-A4.md,
-- section 6); gate step pools (firmiana-tests/pools) has the same at every depth.


v () =
    let
        h0 z0 =
            let
                h1 z1 =
                    let
                        h2 z2 =
                            let
                                h3 z3 =
                                    let
                                        f x =
                                            let
                                                g y =
                                                    y
                                            in
                                            ( g x, g x )
                                    in
                                    ( f 1, f "a" )
                            in
                            h3 ()
                    in
                    h2 ()
            in
            h1 ()
    in
    h0 ()
