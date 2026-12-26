module FmnOverlayBrowser exposing
    ( application, back, browserApplication, browserDocument, browserProgram, currentUrl, document
    , element, forward, load, locationHref, navKey, navigate, on, onEvent, pushUrl, reload, reloadAndSkipCache, replaceUrl, sandbox
    , urlRequestOf, focus, blur, getViewport, getViewportOf, setViewport, setViewportOf, getElement, domCall
    )

{-| Firmiana DOM-b: `Browser.sandbox` and `Browser.element` on the C path (docs/DOM-DESIGN.md section 6, Firmiana.Mono.BrowserProgram).
Compiled only into projects that depend on elm/browser (Firmiana.Mono.Overlay); the specializer redirects the two functions here.
Both are Elm's (elm/browser 1.0.2: sandbox wraps element), on `browserProgram`, which stands for `Elm.Kernel.Browser.element`: the
specializer takes its call as a `Platform.worker` with a view (the Elm body below is never used). The signatures are elm/browser's
(the specializer keys the clones by the variables of Browser.sandbox and Browser.element: same names, same order).
-}

import Browser
import Browser.Dom
import Browser.Navigation
import Json.Decode
import Json.Encode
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


{-| DOM-c: VirtualDom.on of a project with elm/browser is redirected here (Firmiana.Mono.Overlay). The kernel `onEvent` keeps the
Handler and the functions that read its decoded value, so the C runtime reads `( msg, Bool )` and the Custom record without
knowing their layouts (runtime/fmn_vdom.h fmn_vdom_on_ev, runtime/fmn_vdom_event.h).
-}
on : String -> VirtualDom.Handler msg -> VirtualDom.Attribute msg
on key handler =
    onEvent key handler Tuple.first Tuple.second .message .stopPropagation .preventDefault


{-| kernel: Firmiana.Mono.VDom.onEventId (the body is never used)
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


{-| Browser.Dom (DOM-d): Elm's `_Browser_withNode` and `_Browser_withWindow` run in the next animation frame; here every call is the
kernel `domCall`, answered by the host in the next animation frame (in request order, as rAF): the answer is JSON for the values, a
failure the element's id (NotFound).
-}
focus : String -> Task Browser.Dom.Error ()
focus id =
    Task.map (\_ -> ()) (Task.mapError Browser.Dom.NotFound (domCall "focus" id))


blur : String -> Task Browser.Dom.Error ()
blur id =
    Task.map (\_ -> ()) (Task.mapError Browser.Dom.NotFound (domCall "blur" id))


getViewport : Task x Browser.Dom.Viewport
getViewport =
    Task.map (decodeOr viewportDecoder zeroViewport) (Task.onError (\_ -> Task.succeed "") (domCall "viewport" ""))


getViewportOf : String -> Task Browser.Dom.Error Browser.Dom.Viewport
getViewportOf id =
    Task.map (decodeOr viewportDecoder zeroViewport) (Task.mapError Browser.Dom.NotFound (domCall "viewportOf" id))


setViewport : Float -> Float -> Task x ()
setViewport x y =
    Task.map (\_ -> ()) (Task.onError (\_ -> Task.succeed "") (domCall "setViewport" (Json.Encode.encode 0 (Json.Encode.list Json.Encode.float [ x, y ]))))


setViewportOf : String -> Float -> Float -> Task Browser.Dom.Error ()
setViewportOf id x y =
    Task.map (\_ -> ())
        (Task.mapError Browser.Dom.NotFound
            (domCall "setViewportOf" (Json.Encode.encode 0 (Json.Encode.list identity [ Json.Encode.string id, Json.Encode.float x, Json.Encode.float y ])))
        )


getElement : String -> Task Browser.Dom.Error Browser.Dom.Element
getElement id =
    Task.map (decodeOr elementDecoder zeroElement) (Task.mapError Browser.Dom.NotFound (domCall "element" id))


{-| kernel: op and request to the host, answered in the next animation frame (runtime/fmn_browser.h)
-}
domCall : String -> String -> Task String String
domCall op req =
    domCall op req


decodeOr : Json.Decode.Decoder a -> a -> String -> a
decodeOr decoder zero text =
    Result.withDefault zero (Json.Decode.decodeString decoder text)


sizeDecoder : Json.Decode.Decoder { width : Float, height : Float }
sizeDecoder =
    Json.Decode.map2 (\w h -> { width = w, height = h }) (Json.Decode.field "width" Json.Decode.float) (Json.Decode.field "height" Json.Decode.float)


boxDecoder : Json.Decode.Decoder { x : Float, y : Float, width : Float, height : Float }
boxDecoder =
    Json.Decode.map4 (\x y w h -> { x = x, y = y, width = w, height = h })
        (Json.Decode.field "x" Json.Decode.float)
        (Json.Decode.field "y" Json.Decode.float)
        (Json.Decode.field "width" Json.Decode.float)
        (Json.Decode.field "height" Json.Decode.float)


viewportDecoder : Json.Decode.Decoder Browser.Dom.Viewport
viewportDecoder =
    Json.Decode.map2 (\s v -> { scene = s, viewport = v }) (Json.Decode.field "scene" sizeDecoder) (Json.Decode.field "viewport" boxDecoder)


elementDecoder : Json.Decode.Decoder Browser.Dom.Element
elementDecoder =
    Json.Decode.map3 (\s v e -> { scene = s, viewport = v, element = e })
        (Json.Decode.field "scene" sizeDecoder)
        (Json.Decode.field "viewport" boxDecoder)
        (Json.Decode.field "element" boxDecoder)


zeroViewport : Browser.Dom.Viewport
zeroViewport =
    { scene = { width = 0, height = 0 }, viewport = { x = 0, y = 0, width = 0, height = 0 } }


zeroElement : Browser.Dom.Element
zeroElement =
    { scene = zeroViewport.scene, viewport = zeroViewport.viewport, element = zeroViewport.viewport }
