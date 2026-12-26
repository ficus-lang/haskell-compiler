port module Other exposing (name, sub)


port income : (String -> msg) -> Sub msg


name : String
name =
    "other"


sub : Sub ()
sub =
    income (\_ -> ())
