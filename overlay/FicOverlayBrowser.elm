module FicOverlayBrowser exposing (browserProgram, element, sandbox)

{-| Ficus DOM-b: `Browser.sandbox` and `Browser.element` on the C path (docs/DOM-DESIGN.md section 6, Ficus.Mono.BrowserProgram).
Compiled only into projects that depend on elm/browser (Ficus.Mono.Overlay); the specializer redirects the two functions here.
Both are Elm's (elm/browser 1.0.2: sandbox wraps element), on `browserProgram`, which stands for `Elm.Kernel.Browser.element`: the
specializer takes its call as a `Platform.worker` with a view (the Elm body below is never used). The signatures are elm/browser's
(the specializer keys the clones by the variables of Browser.sandbox and Browser.element: same names, same order).
-}

import VirtualDom


sandbox : { init : model, view : model -> VirtualDom.Node msg, update : msg -> model -> model } -> Program () model msg
sandbox impl =
    browserProgram
        { init = \() -> ( impl.init, Cmd.none )
        , view = \model -> impl.view model
        , update = \msg model -> ( impl.update msg model, Cmd.none )
        , subscriptions = \_ -> Sub.none
        }


element : { init : flags -> ( model, Cmd msg ), view : model -> VirtualDom.Node msg, update : msg -> model -> ( model, Cmd msg ), subscriptions : model -> Sub msg } -> Program flags model msg
element impl =
    browserProgram
        { init = \flags -> impl.init flags
        , view = \model -> impl.view model
        , update = \msg model -> impl.update msg model
        , subscriptions = \model -> impl.subscriptions model
        }


{-| kernel: Elm.Kernel.Browser.element
-}
browserProgram : { init : flags -> ( model, Cmd msg ), view : model -> VirtualDom.Node msg, update : msg -> model -> ( model, Cmd msg ), subscriptions : model -> Sub msg } -> Program flags model msg
browserProgram impl =
    Platform.worker { init = impl.init, update = impl.update, subscriptions = impl.subscriptions }
