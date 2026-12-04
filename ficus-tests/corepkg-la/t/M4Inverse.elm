module M4Inverse exposing (main)

import Math.Matrix4 as M exposing (Mat4)
import Math.Vector3 as V exposing (vec3)
import Support as T


main : Program () (List ()) Never
main =
    Platform.worker
        { init = \flags -> ( T.logAll (checks flags), Cmd.none )
        , update = \_ m -> ( m, Cmd.none )
        , subscriptions = \_ -> Sub.none
        }


a : Mat4
a =
    M.fromRecord { m11 = 2, m21 = 0.5, m31 = -1, m41 = 0.25, m12 = 0.1, m22 = 3, m32 = 0.75, m42 = -0.5, m13 = 1.5, m23 = -2, m33 = 4, m43 = 0.125, m14 = 7, m24 = -8, m34 = 9, m44 = 1.25 }


b : Mat4
b =
    M.fromRecord { m11 = 0.3, m21 = -0.7, m31 = 1.1, m41 = 0, m12 = 2.2, m22 = 0.9, m32 = -1.3, m42 = 0, m13 = 0.4, m23 = 1.7, m33 = 0.6, m43 = 0, m14 = -3.1, m24 = 4.1, m34 = 5.9, m44 = 1 }


seq : Mat4
seq =
    M.fromRecord { m11 = 1, m21 = 2, m31 = 3, m41 = 4, m12 = 5, m22 = 6, m32 = 7, m42 = 8, m13 = 9, m23 = 10, m33 = 11, m43 = 12, m14 = 13, m24 = 14, m34 = 15, m44 = 16 }


zero : Mat4
zero =
    M.fromRecord { m11 = 0, m21 = 0, m31 = 0, m41 = 0, m12 = 0, m22 = 0, m32 = 0, m42 = 0, m13 = 0, m23 = 0, m33 = 0, m43 = 0, m14 = 0, m24 = 0, m34 = 0, m44 = 0 }


ortho : Mat4
ortho =
    M.makeRotate 0.7 (vec3 1 2 3) |> M.mul (M.makeTranslate3 4 (-5) 6)


nan : Float
nan =
    0 / 0


inf : Float
inf =
    1 / 0


checks : () -> List ( String, String )
checks _ =
    [ ( "a", T.mm (M.inverse a) )
    , ( "b", T.mm (M.inverse b) )
    , ( "identity", T.mm (M.inverse M.identity) )
    , ( "roundTrip", T.mm (Maybe.map (M.mul a) (M.inverse a)) )
    , ( "twice", T.mm (Maybe.andThen M.inverse (M.inverse a)) )
    , ( "zero", T.mm (M.inverse (M.makeScale3 0 0 0 |> M.scale3 0 0 0 |> M.mul zero)) )
    , ( "allZero", T.mm (M.inverse zero) )
    , ( "sequence", T.mm (M.inverse seq) )
    , ( "flat", T.mm (M.inverse (M.makeScale3 0 1 1)) )
    , ( "negZeroDet", T.mm (M.inverse (M.makeScale3 (-0.0) 1 1)) )
    , ( "hugeDet", T.mm (M.inverse (M.makeScale3 1.0e200 1.0e200 1.0e200)) )
    , ( "underflowDet", T.mm (M.inverse (M.makeScale3 1.0e-120 1.0e-120 1.0e-120)) )
    , ( "smallDet", T.mm (M.inverse (M.makeScale3 1.0e-100 1.0e-100 1.0e-100)) )
    , ( "nan", T.mm (M.inverse (M.makeScale3 nan 1 1)) )
    , ( "inf", T.mm (M.inverse (M.makeScale3 inf 1 1)) )
    , ( "orthonormal", T.m4 (M.inverseOrthonormal ortho) )
    , ( "orthonormalProduct", T.m4 (M.mul ortho (M.inverseOrthonormal ortho)) )
    , ( "orthonormalAny", T.m4 (M.inverseOrthonormal a) )
    , ( "orthonormalZero", T.m4 (M.inverseOrthonormal zero) )
    , ( "orthonormalInf", T.m4 (M.inverseOrthonormal (M.makeTranslate3 inf nan 0)) )
    ]
