module FieldRows exposing (main)

-- FIX-FIELDS: extensible records with field names that are not ASCII, in functions, aliases and custom types; the row adds fields that come
-- between the named ones in the order by bytes, and in another place in the order by characters.


type alias WithÉ r =
    { r | é : Int, ab : String }


type alias Full =
    WithÉ { ö : String, aa : Int, a中 : Int, abcd : String }


type alias Plain =
    { é : Int, ab : String, ö : String, aa : Int, a中 : Int, abcd : String }


type Holder r
    = Holder { r | λ : Int, kk : String }


show : String -> a -> ()
show label x =
    let
        _ =
            Debug.log label x
    in
    ()


read : { r | é : Int, ab : String } -> String
read r =
    r.ab ++ String.fromInt r.é


bump : { r | é : Int } -> { r | é : Int }
bump r =
    { r | é = r.é + 1 }


rename : WithÉ r -> WithÉ r
rename r =
    { r | ab = r.ab ++ "!", é = r.é * 2 }


pattern : { r | ab : String, é : Int } -> ( Int, String )
pattern { é, ab } =
    ( é, ab )


twice : ({ r | é : Int } -> { r | é : Int }) -> { r | é : Int } -> List { r | é : Int }
twice f r =
    [ r, f r, f (f r) ]


same : { r | é : Int, ab : String } -> { r | é : Int, ab : String } -> Bool
same a b =
    a == b


holder : Holder r -> ( Int, String )
holder (Holder h) =
    ( h.λ, h.kk )


full : Int -> Full
full n =
    { é = n, ab = "ab", ö = "ö", aa = n + 1, a中 = n + 2, abcd = "abcd" }


checks : Int -> List ()
checks n =
    let
        f =
            full n

        p =
            Plain n "AB" "Ö" (n + 1) (n + 2) "ABCD"

        small =
            { é = n, ab = "s" }
    in
    [ show "full" f
    , show "read" ( read f, read p, read small )
    , show "bump" ( bump f, bump p, bump small )
    , show "bump fields" ( (bump p).ö, (bump p).a中, (bump p).abcd )
    , show "rename" ( rename f, rename p, rename small )
    , show "pattern" ( pattern f, pattern p, pattern small )
    , show "twice" (twice bump p)
    , show "same" ( same f p, same f f, same p (rename p) )
    , show "holder" ( holder (Holder { λ = n, kk = "k" }), holder (Holder { λ = n, kk = "k", é = "e", ab = 2.5, zz = [ n ] }) )
    , show "held" (Holder { λ = n, kk = "k", é = "e", ab = 2.5, zz = [ n ] })
    , show "held equal" (Holder { λ = n, kk = "k", ab = 2 } == Holder { ab = 2, λ = 1, kk = "k" })
    , show "accessor" ( .é f + .é small, List.map .ö [ f, p ] )
    ]


main : Program () () ()
main =
    Platform.worker
        { init = \_ -> ( List.foldl (\_ m -> m) () (checks (List.length [ () ])), Cmd.none )
        , update = \_ m -> ( m, Cmd.none )
        , subscriptions = \_ -> Sub.none
        }
