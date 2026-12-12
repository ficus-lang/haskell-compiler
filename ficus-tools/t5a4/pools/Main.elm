module Main exposing (v)

-- T5-A4: a valid program that Elm 0.19.3 rejects (TYPE MISMATCH) at exactly this depth of nested definitions: the solver
-- outgrows its 8 pools in the innermost `let`, and what is registered in the grown copy is lost to the outer ones
-- (Type.Solve, growPools), so `f` is not generalized. One definition more or fewer and it is accepted. Both stores keep this.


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
