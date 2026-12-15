-- AT-USE rhs (the uses in update are specialized after the let: Elm evaluates the right hand side once, this compiler at each use)
module Main exposing (main)

import Task


type Msg
    = Tick Int


type Box a
    = Box a Int


send : Int -> Cmd Msg
send k =
    Task.perform Tick (Task.succeed k)


main : Program () Int Msg
main =
    let
        (( e, k ) as p) =
            ( [], Debug.log "rhs" 1 )
    in
    Platform.worker
        { init = \() -> ( k + List.length (1.5 :: e) + round (k + 0.5), send 1 )
        , update =
            \(Tick i) model ->
                let
                    _ =
                        Debug.log "upd" ( "s" :: e, k + 0.5, ( Tuple.second p + i, 2.5 :: Tuple.first p ) )
                in
                ( model + i
                , if i < 2 then
                    send (i + 1)

                  else
                    Cmd.none
                )
        , subscriptions = \_ -> Sub.none
        }
