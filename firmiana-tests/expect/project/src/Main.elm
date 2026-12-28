module Main exposing (main)

import Deep.Names
import Math


main : Program () () ()
main =
    Platform.worker
        { init = \_ -> ( (), Cmd.none )
        , update = \_ m -> ( m, Cmd.none )
        , subscriptions = \_ -> Sub.none
        }


{-# EXPECT Math.double Deep.Names.fmnExpect1 == 2 #-}
