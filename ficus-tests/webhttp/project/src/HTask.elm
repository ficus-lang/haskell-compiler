module HTask exposing (main)

-- WEB-http: Http.task and riskyTask with string and bytes resolvers, errors through the task, a chain of two requests, a timeout

import Bytes
import Common exposing (Msg(..), line, run)
import Http
import Task


main =
    run steps []


resolveString : Http.Response String -> Result String String
resolveString r =
    case r of
        Http.GoodStatus_ m body ->
            Ok (String.fromInt m.statusCode ++ " " ++ body)

        other ->
            Err (Common.showResponse identity other)


get base path =
    Http.task { method = "GET", headers = [], url = base ++ path, body = Http.emptyBody, resolver = Http.stringResolver resolveString, timeout = Nothing }


steps base refused =
    [ Task.attempt (line "task") (get base "/text")
    , Task.attempt (line "task 404") (get base "/status/404")
    , Task.attempt (line "task refused") (get "" refused)
    , Task.attempt (line "task chain") (get base "/text" |> Task.andThen (\a -> get base "/json" |> Task.map (\b -> a ++ " + " ++ b)))
    , Task.attempt (line "risky bytes")
        (Http.riskyTask
            { method = "POST", headers = [], url = base ++ "/echo", body = Http.stringBody "text/plain" "abc"
            , resolver = Http.bytesResolver (\r -> case r of
                                                    Http.GoodStatus_ _ b -> Ok (Bytes.width b)
                                                    _ -> Err "not good")
            , timeout = Nothing
            })
    , Task.attempt (line "task timeout")
        (Http.task { method = "GET", headers = [], url = base ++ "/delay/600", body = Http.emptyBody, resolver = Http.stringResolver resolveString, timeout = Just 100 })
    , Task.perform (line "task then perform") (get base "/text" |> Task.onError (\e -> Task.succeed e))
    ]
