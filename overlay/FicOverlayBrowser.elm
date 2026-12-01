module FicOverlayBrowser exposing
    ( application, back, browserApplication, browserDocument, browserProgram, currentUrl, document
    , element, forward, load, locationHref, navKey, navigate, on, onEvent, pushUrl, reload, reloadAndSkipCache, replaceUrl, sandbox
    , urlRequestOf
    )

{-| Ficus DOM-b: `Browser.sandbox` and `Browser.element` on the C path (docs/DOM-DESIGN.md section 6, Ficus.Mono.BrowserProgram).
Compiled only into projects that depend on elm/browser (Ficus.Mono.Overlay); the specializer redirects the two functions here.
Both are Elm's (elm/browser 1.0.2: sandbox wraps element), on `browserProgram`, which stands for `Elm.Kernel.Browser.element`: the
specializer takes its call as a `Platform.worker` with a view (the Elm body below is never used). The signatures are elm/browser's
(the specializer keys the clones by the variables of Browser.sandbox and Browser.element: same names, same order).
-}

import Browser
import Browser.Navigation
import Task exposing (Task)
import Url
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



-- DOM-d: Browser.document, Browser.application, Browser.Navigation, and the kernels of Browser.Events (docs/DOM-DESIGN.md section 8)


{-| Elm's `_Browser_document`: the view gives the title and `body` around the document's body (Elm's `_VirtualDom_node('body')`);
the C runtime sets the title after the patches, when it changed.
-}
document : { init : flags -> ( model, Cmd msg ), view : model -> Browser.Document msg, update : msg -> model -> ( model, Cmd msg ), subscriptions : model -> Sub msg } -> Program flags model msg
document impl =
    browserDocument
        { init = \flags -> impl.init flags
        , view = \model -> docView (impl.view model)
        , update = \msg model -> impl.update msg model
        , subscriptions = \model -> impl.subscriptions model
        }


{-| Elm's `_Browser_application`: init gets the URL of the page and the key; `urlChange` is Elm's `key()` (popstate and the
navigation commands), `urlRequest` the click on a link that `divertHrefToApp` intercepted (its `href`).
-}
application :
    { init : flags -> Url.Url -> Browser.Navigation.Key -> ( model, Cmd msg )
    , view : model -> Browser.Document msg
    , update : msg -> model -> ( model, Cmd msg )
    , subscriptions : model -> Sub msg
    , onUrlRequest : Browser.UrlRequest -> msg
    , onUrlChange : Url.Url -> msg
    }
    -> Program flags model msg
application impl =
    browserApplication
        { init = \flags -> impl.init flags (currentUrl ()) (navKey ())
        , view = \model -> docView (impl.view model)
        , update = \msg model -> impl.update msg model
        , subscriptions = \model -> impl.subscriptions model
        , urlChange = \u -> impl.onUrlChange (currentUrl u)
        , urlRequest = \href -> impl.onUrlRequest (urlRequestOf href)
        }


docView : Browser.Document msg -> ( String, VirtualDom.Node msg )
docView doc =
    ( doc.title, VirtualDom.node "body" [] doc.body )


{-| kernel: Elm.Kernel.Browser.document (taken as Platform.worker with a view, as browserProgram)
-}
browserDocument : { init : flags -> ( model, Cmd msg ), view : model -> ( String, VirtualDom.Node msg ), update : msg -> model -> ( model, Cmd msg ), subscriptions : model -> Sub msg } -> Program flags model msg
browserDocument impl =
    Platform.worker { init = impl.init, update = impl.update, subscriptions = impl.subscriptions }


{-| kernel: Elm.Kernel.Browser.application (taken as Platform.worker with a view and the two URL functions)
-}
browserApplication :
    { init : flags -> ( model, Cmd msg )
    , view : model -> ( String, VirtualDom.Node msg )
    , update : msg -> model -> ( model, Cmd msg )
    , subscriptions : model -> Sub msg
    , urlChange : () -> msg
    , urlRequest : String -> msg
    }
    -> Program flags model msg
browserApplication impl =
    Platform.worker { init = impl.init, update = impl.update, subscriptions = impl.subscriptions }


{-| Elm's `_Browser_getUrl`
-}
currentUrl : () -> Url.Url
currentUrl u =
    let
        href =
            locationHref u
    in
    case Url.fromString href of
        Just url ->
            url

        Nothing ->
            Debug.todo ("Browser.application programs cannot handle URLs like this:\n\n    " ++ href ++ "\n\nWhat is the root? The root of your file system? Try looking at this program with `elm reactor` or some other server.")


{-| the decision of Elm's divertHrefToApp listener: Internal when protocol, host and port equal the page's
-}
urlRequestOf : String -> Browser.UrlRequest
urlRequestOf href =
    let
        curr =
            currentUrl ()
    in
    case Url.fromString href of
        Just next ->
            if curr.protocol == next.protocol && curr.host == next.host && curr.port_ == next.port_ then
                Browser.Internal next

            else
                Browser.External href

        Nothing ->
            Browser.External href


{-| kernel: the page's location.href
-}
locationHref : () -> String
locationHref u =
    locationHref u


{-| kernel: the Navigation.Key of the program (Elm's `key` function; here the constructor of `type Key = Key`)
-}
navKey : () -> Browser.Navigation.Key
navKey u =
    navKey u


{-| Browser.Navigation: Elm's `_Browser_pushUrl`, `replaceUrl`, `go`, `load`, `reload`. The task never completes; push, replace and go
send onUrlChange at once (Elm's `key()`), inside the binding.
-}
pushUrl : Browser.Navigation.Key -> String -> Cmd msg
pushUrl _ url =
    Task.perform never (navigate 0 url)


replaceUrl : Browser.Navigation.Key -> String -> Cmd msg
replaceUrl _ url =
    Task.perform never (navigate 1 url)


back : Browser.Navigation.Key -> Int -> Cmd msg
back _ n =
    Task.perform never (navigate 2 (String.fromInt (negate n)))


forward : Browser.Navigation.Key -> Int -> Cmd msg
forward _ n =
    Task.perform never (navigate 2 (String.fromInt n))


load : String -> Cmd msg
load url =
    Task.perform never (navigate 3 url)


reload : Cmd msg
reload =
    Task.perform never (navigate 4 "")


reloadAndSkipCache : Cmd msg
reloadAndSkipCache =
    Task.perform never (navigate 5 "")


{-| kernel: a navigation (0 push, 1 replace, 2 go by the Int in the String, 3 load, 4 reload, 5 reload skipping the cache)
-}
navigate : Int -> String -> Task Never Never
navigate op url =
    navigate op url
