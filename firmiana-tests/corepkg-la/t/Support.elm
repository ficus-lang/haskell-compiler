module Support exposing (b, f, floats, fs, logAll, m4, mm, v2, v3, v4)

{-| Formatting shared by the test programs. Debug.toString of the vector types differs by design (see README), so values are
printed component by component, and -0 is told apart from 0.
-}

import Math.Matrix4 as M4 exposing (Mat4)
import Math.Vector2 as V2 exposing (Vec2)
import Math.Vector3 as V3 exposing (Vec3)
import Math.Vector4 as V4 exposing (Vec4)


f : Float -> String
f x =
    if x == 0 && 1 / x < 0 then
        "-0"

    else
        String.fromFloat x


fs : List Float -> String
fs xs =
    String.join " " (List.map f xs)


b : Bool -> String
b x =
    if x then
        "True"

    else
        "False"


v2 : Vec2 -> String
v2 v =
    fs [ V2.getX v, V2.getY v ]


v3 : Vec3 -> String
v3 v =
    fs [ V3.getX v, V3.getY v, V3.getZ v ]


v4 : Vec4 -> String
v4 v =
    fs [ V4.getX v, V4.getY v, V4.getZ v, V4.getW v ]


m4 : Mat4 -> String
m4 m =
    let
        r =
            M4.toRecord m
    in
    fs [ r.m11, r.m21, r.m31, r.m41, r.m12, r.m22, r.m32, r.m42, r.m13, r.m23, r.m33, r.m43, r.m14, r.m24, r.m34, r.m44 ]


mm : Maybe Mat4 -> String
mm m =
    case m of
        Just x ->
            "Just " ++ m4 x

        Nothing ->
            "Nothing"


{-| `n` pseudo random Floats of mixed sign and size, the same on every target (the products stay below 2^53).
-}
floats : Int -> Int -> List Float
floats n seed =
    if n <= 0 then
        []

    else
        let
            s =
                modBy 2147483647 (seed * 48271)
        in
        (toFloat s / 2147483647 * 2 - 1) * size (modBy 7 s) :: floats (n - 1) s


size : Int -> Float
size k =
    case k of
        0 ->
            0.001

        1 ->
            1000

        2 ->
            1.0e-40

        3 ->
            1.0e40

        _ ->
            10


logAll : List ( String, String ) -> List ()
logAll checks =
    case checks of
        [] ->
            []

        ( name, text ) :: rest ->
            let
                _ =
                    Debug.log name text
            in
            logAll rest
