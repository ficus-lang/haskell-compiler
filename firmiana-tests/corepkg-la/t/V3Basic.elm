module V3Basic exposing (main)

import Math.Vector3 as V exposing (vec3)
import Support as T


main : Program () (List ()) Never
main =
    Platform.worker
        { init = \flags -> ( T.logAll (checks flags), Cmd.none )
        , update = \_ m -> ( m, Cmd.none )
        , subscriptions = \_ -> Sub.none
        }


checks : () -> List ( String, String )
checks _ =
    [ ( "make", T.v3 (vec3 1.5 (-2) 3.25) )
    , ( "getX", T.f (V.getX (vec3 1.5 (-2) 3.25)) )
    , ( "getY", T.f (V.getY (vec3 1.5 (-2) 3.25)) )
    , ( "getZ", T.f (V.getZ (vec3 1.5 (-2) 3.25)) )
    , ( "setX", T.v3 (V.setX 42.5 (vec3 1.5 (-2) 3.25)) )
    , ( "setY", T.v3 (V.setY 42.5 (vec3 1.5 (-2) 3.25)) )
    , ( "setZ", T.v3 (V.setZ 42.5 (vec3 1.5 (-2) 3.25)) )
    , ( "toRecord", T.fs [ (V.toRecord (vec3 1.5 (-2) 3.25)).x, (V.toRecord (vec3 1.5 (-2) 3.25)).y, (V.toRecord (vec3 1.5 (-2) 3.25)).z ] )
    , ( "fromRecord", T.v3 (V.fromRecord { x = 7, y = -8.5, z = 9.75 }) )
    , ( "add", T.v3 (V.add (vec3 1.5 (-2) 3.25) (vec3 0.1 0.2 0.3)) )
    , ( "addSwapped", T.v3 (V.add (vec3 0.1 0.2 0.3) (vec3 1.5 (-2) 3.25)) )
    , ( "sub", T.v3 (V.sub (vec3 1.5 (-2) 3.25) (vec3 0.1 0.2 0.3)) )
    , ( "subSwapped", T.v3 (V.sub (vec3 0.1 0.2 0.3) (vec3 1.5 (-2) 3.25)) )
    , ( "direction", T.v3 (V.direction (vec3 1.5 (-2) 3.25) (vec3 0.1 0.2 0.3)) )
    , ( "directionSwapped", T.v3 (V.direction (vec3 0.1 0.2 0.3) (vec3 1.5 (-2) 3.25)) )
    , ( "negate", T.v3 (V.negate (vec3 1.5 (-2) 3.25)) )
    , ( "negate2", T.v3 (V.negate (vec3 0.1 0.2 0.3)) )
    , ( "normalize", T.v3 (V.normalize (vec3 1.5 (-2) 3.25)) )
    , ( "normalize2", T.v3 (V.normalize (vec3 0.1 0.2 0.3)) )
    , ( "length", T.f (V.length (vec3 1.5 (-2) 3.25)) )
    , ( "length2", T.f (V.length (vec3 0.1 0.2 0.3)) )
    , ( "lengthSquared", T.f (V.lengthSquared (vec3 1.5 (-2) 3.25)) )
    , ( "lengthSquared2", T.f (V.lengthSquared (vec3 0.1 0.2 0.3)) )
    , ( "distance", T.f (V.distance (vec3 1.5 (-2) 3.25) (vec3 0.1 0.2 0.3)) )
    , ( "distanceSquared", T.f (V.distanceSquared (vec3 1.5 (-2) 3.25) (vec3 0.1 0.2 0.3)) )
    , ( "dot", T.f (V.dot (vec3 1.5 (-2) 3.25) (vec3 0.1 0.2 0.3)) )
    , ( "scale", T.v3 (V.scale 0.3 (vec3 1.5 (-2) 3.25)) )
    , ( "scaleNeg", T.v3 (V.scale (-3) (vec3 0.1 0.2 0.3)) )
    , ( "partial", String.join " | " (List.map (V.add (vec3 1.5 (-2) 3.25) >> T.v3) [ (vec3 1.5 (-2) 3.25), (vec3 0.1 0.2 0.3) ]) )
    , ( "i", T.v3 V.i )
    , ( "j", T.v3 V.j )
    , ( "k", T.v3 V.k )
    , ( "cross", T.v3 (V.cross (vec3 1.5 (-2) 3.25) (vec3 0.1 0.2 0.3)) )
    , ( "crossSwapped", T.v3 (V.cross (vec3 0.1 0.2 0.3) (vec3 1.5 (-2) 3.25)) )
    , ( "crossIJ", T.v3 (V.cross V.i V.j) )
    ]
