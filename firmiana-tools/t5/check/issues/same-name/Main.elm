module Main exposing (main)


type Shape
    = Dot
    | Circle { name : String, size : Int }
    | Square { name : String, corner : Bool }


text : String
text =
    (case Circle { name = "c", size = 1 } of
        Circle r ->
            r.name

        Square r ->
            r.name

        Dot ->
            ""
    )
        ++ (case Square { name = "s", corner = True } of
                Circle r ->
                    r.name

                Square r ->
                    r.name

                Dot ->
                    ""
           )


main : Program () () ()
main =
    Platform.worker { init = \_ -> ( Debug.log text (), Cmd.none ), update = \_ m -> ( m, Cmd.none ), subscriptions = \_ -> Sub.none }
