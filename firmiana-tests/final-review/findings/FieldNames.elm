module FieldNames exposing (main)


type alias P =
    { é : List Int, ab : String }


make : Int -> P
make n =
    P (List.range n 3) (String.fromInt n)


out n =
    let
        p =
            make n
    in
    ( p.é, p.ab )


main : Program () () ()
main =
    Platform.worker { init = \_ -> ( Debug.log "x" (out 1) |> \_ -> (), Cmd.none ), update = \_ m -> ( m, Cmd.none ), subscriptions = \_ -> Sub.none }
