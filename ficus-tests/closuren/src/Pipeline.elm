module Pipeline exposing (main)

-- CLOSURE-N: decoders of records with more than 9 fields: a local decoder pipeline (NoRedInk/elm-json-decode-pipeline
-- style: succeed R |> required ... |> optional ...), Json.Decode.map8 chains (a map8 whose function is a partial
-- application of a 12 field constructor) and the Maybe applicative pipeline of the sweep's repro.

import Json.Decode as D exposing (Decoder)


type alias R12 =
    { a : Int, b : String, c : Float, d : Bool, e : Int, f : String, g : List Int, h : Maybe String, i : Int, j : String, k : Float, l : Int }


type alias R16 =
    { f0 : Int, f1 : Int, f2 : Int, f3 : Int, f4 : Int, f5 : Int, f6 : Int, f7 : Int, f8 : String, f9 : String, f10 : String, f11 : String, f12 : String, f13 : String, f14 : String, f15 : String }


type alias R10 =
    { g0 : Int, g1 : Int, g2 : Int, g3 : Int, g4 : Int, g5 : Int, g6 : Int, g7 : Int, g8 : Int, g9 : Int }


required : String -> Decoder a -> Decoder (a -> b) -> Decoder b
required key valDecoder decoder =
    custom (D.field key valDecoder) decoder


optional : String -> Decoder a -> a -> Decoder (a -> b) -> Decoder b
optional key valDecoder fallback decoder =
    custom (D.oneOf [ D.field key valDecoder, D.succeed fallback ]) decoder


custom : Decoder a -> Decoder (a -> b) -> Decoder b
custom =
    D.map2 (|>)


r12 : Decoder R12
r12 =
    D.succeed R12
        |> required "a" D.int
        |> required "b" D.string
        |> required "c" D.float
        |> required "d" D.bool
        |> optional "e" D.int 42
        |> required "f" D.string
        |> required "g" (D.list D.int)
        |> optional "h" (D.map Just D.string) Nothing
        |> required "i" D.int
        |> required "j" D.string
        |> optional "k" D.float 0.5
        |> required "l" D.int


r16 : Decoder R16
r16 =
    let
        s n =
            D.field ("s" ++ String.fromInt n) D.string
    in
    D.map8 R16
        (D.field "n0" D.int)
        (D.field "n1" D.int)
        (D.field "n2" D.int)
        (D.field "n3" D.int)
        (D.field "n4" D.int)
        (D.field "n5" D.int)
        (D.field "n6" D.int)
        (D.field "n7" D.int)
        |> D.andThen (\fn -> D.map8 fn (s 8) (s 9) (s 10) (s 11) (s 12) (s 13) (s 14) (s 15))


-- map8 chained with map4: R12 again, built with the constructor split 8 + 4
r12map : Decoder R12
r12map =
    D.map8 R12
        (D.field "a" D.int)
        (D.field "b" D.string)
        (D.field "c" D.float)
        (D.field "d" D.bool)
        (D.field "e" D.int)
        (D.field "f" D.string)
        (D.field "g" (D.list D.int))
        (D.field "h" (D.nullable D.string))
        |> D.andThen (\fn -> D.map4 fn (D.field "i" D.int) (D.field "j" D.string) (D.field "k" D.float) (D.field "l" D.int))


ap : Maybe a -> Maybe (a -> b) -> Maybe b
ap =
    \x g -> Maybe.map2 (|>) x g


r10 : Int -> Maybe R10
r10 k =
    Just R10
        |> ap (Just k)
        |> ap (Just (k + 1))
        |> ap (Just (k + 2))
        |> ap (Just (k + 3))
        |> ap (Just (k + 4))
        |> ap (Just (k + 5))
        |> ap (Just (k + 6))
        |> ap (Just (k + 7))
        |> ap (if k == 0 then Nothing else Just (k + 8))
        |> ap (Just (k + 9))


full : String
full =
    """{"a":1,"b":"bee","c":2.5,"d":true,"e":5,"f":"eff","g":[1,2,3],"h":"aitch","i":9,"j":"jay","k":0.125,"l":12}"""


partial : String
partial =
    """{"a":1,"b":"bee","c":2.5,"d":false,"f":"eff","g":[],"h":null,"i":9,"j":"jay","l":12}"""


bad : String
bad =
    """{"a":1,"b":"bee","c":2.5,"d":true,"f":"eff","g":[1],"i":"nine","j":"jay","l":12}"""


wide : String
wide =
    """{"n0":0,"n1":1,"n2":2,"n3":3,"n4":4,"n5":5,"n6":6,"n7":7,"s8":"8","s9":"9","s10":"10","s11":"11","s12":"12","s13":"13","s14":"14","s15":"15"}"""


main : Program () () ()
main =
    Platform.worker
        { init =
            \_ ->
                let
                    _ =
                        Debug.log "pipeline full" (D.decodeString r12 full)

                    _ =
                        Debug.log "pipeline partial" (D.decodeString r12 partial)

                    _ =
                        Debug.log "pipeline bad" (Result.mapError D.errorToString (D.decodeString r12 bad))

                    _ =
                        Debug.log "pipeline list" (D.decodeString (D.list r12) ("[" ++ full ++ "," ++ partial ++ "," ++ full ++ "]") |> Result.map (List.map .l))

                    _ =
                        Debug.log "map8 r16" (D.decodeString r16 wide)

                    _ =
                        Debug.log "map8 r12" (D.decodeString r12map full)

                    _ =
                        Debug.log "map8 r12 null" (D.decodeString r12map """{"a":1,"b":"b","c":1,"d":false,"e":0,"f":"f","g":[],"h":null,"i":1,"j":"j","k":1,"l":1}""")

                    _ =
                        Debug.log "maybe ap" ( r10 1, r10 0, List.filterMap r10 [ 10, 0, 20 ] |> List.map .g9 )
                in
                ( (), Cmd.none )
        , update = \_ m -> ( m, Cmd.none )
        , subscriptions = \_ -> Sub.none
        }
