module Main exposing (main)

-- R2c-small 2 (R2c finding 5): `==` on two decoders compares the constants they hold structurally, as Elm does, whether or not
-- LIFT-const shares them (the answer must not depend on the optimisation: L37 is no deviation any more). `one` and `two` bind the
-- same constant list to a let name, so it is lifted and shared; the others are built apart.
-- LIFT author/project:Main.one
-- LIFT author/project:Main.two
-- SHARED

import Json.Decode as D
import Json.Encode as E


type Shape
    = Dot
    | Line Int Int
    | Poly (List Shape)


one : Int -> D.Decoder (List Int)
one n =
    let
        xs =
            [ 1, 2 ]
    in
    if n > List.length xs + 100 then
        D.fail ""

    else
        D.succeed xs


two : Int -> D.Decoder (List Int)
two n =
    let
        xs =
            [ 1, 2 ]
    in
    if n > List.length xs + 100 then
        D.fail ""

    else
        D.succeed xs


empty : Int -> D.Decoder (List Int)
empty _ =
    D.succeed []


cases : List ( String, Bool )
cases =
    [ ( "one-two", one 3 == two 3 )
    , ( "one-one", one 3 == one 3 )
    , ( "succeed-int", D.succeed 1 == D.succeed 1 )
    , ( "succeed-int-different", D.succeed 1 == D.succeed 2 )
    , ( "succeed-string", D.succeed "a" == D.succeed "a" )
    , ( "succeed-list", D.succeed [ 1 ] == D.succeed [ 1 ] )
    , ( "succeed-list-different", D.succeed [ 1 ] == D.succeed [ 2 ] )
    , ( "succeed-list-length", D.succeed [ 1 ] == D.succeed [ 1, 2 ] )
    , ( "succeed-empty", empty 1 == empty 2 )
    , ( "succeed-tuple", D.succeed ( 1, "x" ) == D.succeed ( 1, "x" ) )
    , ( "succeed-tuple-different", D.succeed ( 1, "x" ) == D.succeed ( 1, "y" ) )
    , ( "succeed-record", D.succeed { a = 1, b = [ 'c' ] } == D.succeed { a = 1, b = [ 'c' ] } )
    , ( "succeed-record-different", D.succeed { a = 1, b = [ 'c' ] } == D.succeed { a = 1, b = [ 'd' ] } )
    , ( "succeed-maybe", D.succeed (Just 1) == D.succeed (Just 1) )
    , ( "succeed-maybe-different", D.succeed (Just 1) == D.succeed Nothing )
    , ( "succeed-custom", D.succeed (Poly [ Dot, Line 1 2 ]) == D.succeed (Poly [ Dot, Line 1 2 ]) )
    , ( "succeed-custom-different", D.succeed (Poly [ Dot, Line 1 2 ]) == D.succeed (Poly [ Dot, Line 1 3 ]) )
    , ( "succeed-value", D.succeed (E.int 1) == D.succeed (E.int 1) )
    , ( "succeed-nan", D.succeed [ 0 / 0 ] == D.succeed [ 0 / 0 ] )
    , ( "succeed-float", D.succeed [ 1.5 ] == D.succeed [ 1.5 ] )
    , ( "null-list", D.null [ 1 ] == D.null [ 1 ] )
    , ( "null-list-different", D.null [ 1 ] == D.null [ 2 ] )
    , ( "list-of-succeed-list", D.list (D.succeed [ 1 ]) == D.list (D.succeed [ 1 ]) )
    , ( "field-succeed", D.field "a" (D.succeed ( 1, 2 )) == D.field "a" (D.succeed ( 1, 2 )) )
    , ( "field-name", D.field "a" (D.succeed ( 1, 2 )) == D.field "b" (D.succeed ( 1, 2 )) )
    , ( "oneOf", D.oneOf [ D.succeed [ 1 ], D.fail "x" ] == D.oneOf [ D.succeed [ 1 ], D.fail "x" ] )
    , ( "map-same-closure", (let f = String.length in D.map f D.string == D.map f D.string) )
    ]


main : Program () () ()
main =
    Platform.worker
        { init =
            \_ ->
                let
                    _ =
                        List.map (\( k, v ) -> Debug.log k v) cases
                in
                ( (), Cmd.none )
        , update = \_ m -> ( m, Cmd.none )
        , subscriptions = \_ -> Sub.none
        }
