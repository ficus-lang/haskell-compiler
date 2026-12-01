module FicOverlayBrowser exposing (browserProgram, element, on, onEvent, sandbox)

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


{-| DOM-c: VirtualDom.on of a project with elm/browser is redirected here (Ficus.Mono.Overlay). The kernel `onEvent` keeps the
Handler and the functions that read its decoded value, so the C runtime reads `( msg, Bool )` and the Custom record without
knowing their layouts (runtime/fic_vdom.h fic_vdom_on_ev, runtime/fic_vdom_event.h).
-}
on : String -> VirtualDom.Handler msg -> VirtualDom.Attribute msg
on key handler =
    onEvent key handler Tuple.first Tuple.second .message .stopPropagation .preventDefault


{-| kernel: Ficus.Mono.VDom.onEventId (the body is never used)
-}
onEvent :
    String
    -> VirtualDom.Handler msg
    -> (( msg, Bool ) -> msg)
    -> (( msg, Bool ) -> Bool)
    -> ({ message : msg, stopPropagation : Bool, preventDefault : Bool } -> msg)
    -> ({ message : msg, stopPropagation : Bool, preventDefault : Bool } -> Bool)
    -> ({ message : msg, stopPropagation : Bool, preventDefault : Bool } -> Bool)
    -> VirtualDom.Attribute msg
onEvent key handler _ _ _ _ _ =
    VirtualDom.on key handler
