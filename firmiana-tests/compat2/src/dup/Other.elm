port module Other exposing (sub)


port income : (String -> msg) -> Sub msg


sub : Sub ()
sub =
    income (\_ -> ())
