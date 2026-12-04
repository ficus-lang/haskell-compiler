module Main exposing (main)

-- COMPAT-a C2: List.sortWith and List.sortBy in functions that are generic in the element.

import Array


order : (a -> a -> Order) -> List a -> List a
order cmp xs =
    List.sortWith cmp xs


byKey : (a -> Int) -> Array.Array a -> List a
byKey key xs =
    List.sortBy key (Array.toList xs)


descending : ( Int, String ) -> ( Int, String ) -> Order
descending ( a, _ ) ( b, _ ) =
    compare b a


main : Program () () ()
main =
    Platform.worker
        { init =
            \_ ->
                let
                    _ =
                        Debug.log "pairs" (order descending [ ( 1, "a" ), ( 3, "c" ), ( 2, "b" ) ])

                    _ =
                        Debug.log "floats" (order compare [ 2.5, 1.5, 3.5 ])

                    _ =
                        Debug.log "records" (byKey .age (Array.fromList [ { age = 40, name = "x" }, { age = 30, name = "y" } ]))
                in
                ( (), Cmd.none )
        , update = \_ m -> ( m, Cmd.none )
        , subscriptions = \_ -> Sub.none
        }
