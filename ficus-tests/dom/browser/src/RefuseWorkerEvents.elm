module RefuseWorkerEvents exposing (main)

-- DOM-d: Browser.Events in a Platform.worker: refused (a page is needed).

import Browser.Events as E
import Json.Decode as D


main : Program () Int Int
main =
    Platform.worker { init = \_ -> ( 0, Cmd.none ), update = \k m -> ( m + k, Cmd.none ), subscriptions = \_ -> E.onKeyDown (D.succeed 1) }
