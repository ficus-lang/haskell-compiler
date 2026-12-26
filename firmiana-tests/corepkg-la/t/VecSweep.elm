module VecSweep exposing (main)

import Math.Vector2 as V2
import Math.Vector3 as V3
import Math.Vector4 as V4
import Support as T


main : Program () (List ()) Never
main =
    Platform.worker
        { init = \flags -> ( T.logAll (checks flags), Cmd.none )
        , update = \_ m -> ( m, Cmd.none )
        , subscriptions = \_ -> Sub.none
        }


ops4 : V4.Vec4 -> V4.Vec4 -> Float -> List String
ops4 a b k =
    [ T.v4 (V4.add a b)
    , T.v4 (V4.sub a b)
    , T.v4 (V4.negate a)
    , T.v4 (V4.scale k a)
    , T.v4 (V4.normalize a)
    , T.v4 (V4.direction a b)
    , T.fs [ V4.length a, V4.lengthSquared a, V4.distance a b, V4.distanceSquared a b, V4.dot a b ]
    ]


ops3 : V3.Vec3 -> V3.Vec3 -> Float -> List String
ops3 a b k =
    [ T.v3 (V3.add a b)
    , T.v3 (V3.sub a b)
    , T.v3 (V3.negate a)
    , T.v3 (V3.scale k a)
    , T.v3 (V3.normalize a)
    , T.v3 (V3.direction a b)
    , T.fs [ V3.length a, V3.lengthSquared a, V3.distance a b, V3.distanceSquared a b, V3.dot a b ]
    , T.v3 (V3.cross a b)
    ]


ops2 : V2.Vec2 -> V2.Vec2 -> Float -> List String
ops2 a b k =
    [ T.v2 (V2.add a b)
    , T.v2 (V2.sub a b)
    , T.v2 (V2.negate a)
    , T.v2 (V2.scale k a)
    , T.v2 (V2.normalize a)
    , T.v2 (V2.direction a b)
    , T.fs [ V2.length a, V2.lengthSquared a, V2.distance a b, V2.distanceSquared a b, V2.dot a b ]
    ]


at : Int -> List Float -> Float
at i xs =
    Maybe.withDefault 0 (List.head (List.drop i xs))


row : Int -> List ( String, String )
row seed =
    let
        r =
            T.floats 9 seed

        p =
            at 0 r

        q =
            at 1 r

        r2 =
            at 2 r

        s =
            at 3 r

        t =
            at 4 r

        u =
            at 5 r

        v =
            at 6 r

        w =
            at 7 r

        k =
            at 8 r

        a2 =
            V2.vec2 p q

        b2 =
            V2.vec2 r2 s

        a3 =
            V3.vec3 p q r2

        b3 =
            V3.vec3 s t u

        a4 =
            V4.vec4 p q r2 s

        b4 =
            V4.vec4 t u v w

    in
    [ ( "v2", String.join " | " (ops2 a2 b2 k) )
    , ( "v3", String.join " | " (ops3 a3 b3 k) )
    , ( "v4", String.join " | " (ops4 a4 b4 k) )
    ]

checks : () -> List ( String, String )
checks _ =
    List.concatMap row (List.range 1 100)
