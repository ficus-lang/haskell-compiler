port module Ports exposing (name, send)


port send : String -> Cmd msg


name : String
name =
    "p"


{-# EXPECT name == "p" #-}
