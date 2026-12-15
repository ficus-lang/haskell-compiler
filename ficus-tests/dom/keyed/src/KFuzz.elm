module KFuzz exposing (Flags, Model, Msg, main, start, update, view)

-- KEYED-1 (docs/notes/KEYED-1.md): random keyed lists with many duplicate keys. The flags give a seed and the size of the keys'
-- alphabet (negative: no key twice in a list; 100 more, as KProto gives it: the first key is __proto__); every
-- "next" event makes the next tree. #live is drawn by the diff from tree to tree; #fresh has a new key each time, so it is always
-- rendered from nothing: a page is whole when the two have the same content. Random numbers stay below 2^53 (Elm's Int is a double).

import Browser
import Html exposing (Html, button, div, li, span, text)
import Html.Attributes as A
import Html.Events as E
import Html.Keyed as Keyed
import Html.Lazy as Lazy
import Json.Decode as D


type alias Flags =
    { seed : Int, keys : Int }


type Node
    = Txt String
    | El String Int (List Node)
    | Keys String (List ( String, Node ))
    | LazyNode Node
    | LazyInt Int
    | Mapped Int Node


type Msg
    = Next
    | Hit Int
    | Wrap Int Msg


type alias Model =
    { tree : Node, seed : Int, keys : Int, n : Int, log : List String }


main : Program Flags Model Msg
main =
    Browser.element
        { init = \f -> ( start f, Cmd.none )
        , update = \msg m -> ( update msg m, Cmd.none )
        , view = view
        , subscriptions = \_ -> Sub.none
        }


start : Flags -> Model
start f =
    let
        ( kids, s ) =
            children f.keys 2 (f.seed * 7919 + 1)
    in
    { tree = keyed f.keys "ul" kids, seed = s, keys = f.keys, n = 0, log = [] }


update : Msg -> Model -> Model
update msg m =
    case msg of
        Next ->
            let
                ( tree, s ) =
                    change m.keys 2 m.tree m.seed
            in
            { m | tree = tree, seed = s, n = m.n + 1, log = [] }

        _ ->
            { m | log = name msg :: m.log }


name : Msg -> String
name msg =
    case msg of
        Next ->
            "next"

        Hit i ->
            String.fromInt i

        Wrap i sub ->
            "w" ++ String.fromInt i ++ " " ++ name sub



-- VIEW


view : Model -> Html Msg
view m =
    Keyed.node "div"
        []
        [ ( "next", button [ A.id "next", E.on "next" (D.succeed Next) ] [ text (String.fromInt m.n) ] )
        , ( "live", div [ A.id "live" ] [ draw m.tree ] )
        , ( "fresh" ++ String.fromInt m.n, div [ A.id "fresh" ] [ draw m.tree ] )
        , ( "log", div [ A.id "log" ] [ text (String.join "," m.log) ] )
        ]


draw : Node -> Html Msg
draw node =
    case node of
        Txt s ->
            text s

        El s h kids ->
            li (A.class s :: hit h) (List.map draw kids)

        Keys tag kids ->
            Keyed.node tag [] (List.map (\( k, kid ) -> ( k, draw kid )) kids)

        LazyNode kid ->
            Lazy.lazy draw kid

        LazyInt i ->
            Lazy.lazy2 drawInt i "lazy"

        Mapped i kid ->
            Html.map (Wrap i) (draw kid)


drawInt : Int -> String -> Html Msg
drawInt i s =
    span (A.title s :: hit i) [ text (String.fromInt i) ]


hit : Int -> List (Html.Attribute Msg)
hit h =
    if modBy 3 h == 0 then
        []

    else
        [ E.on "hit" (D.succeed (Hit h)) ]



-- RANDOM TREES: a generator takes the seed and gives the next one


step : Int -> Int
step s =
    modBy 2147483647 (s * 48271 + 11)


below : Int -> Int -> ( Int, Int )
below n s =
    let
        t =
            step s
    in
    ( modBy n (t // 7), t )


genKey : Int -> Int -> ( String, Int )
genKey keys s =
    let
        ( i, s1 ) =
            below (modBy 100 (abs keys)) s

        ( odd, s2 ) =
            below 40 s1
    in
    case odd of
        0 ->
            ( "k" ++ String.fromInt i ++ "_elmW6BL", s2 )

        1 ->
            ( "constructor", s2 )

        _ ->
            ( if i == 0 && abs keys >= 100 then
                "__proto__"

              else
                "k" ++ String.fromInt i
            , s2
            )


keyed : Int -> String -> List ( String, Node ) -> Node
keyed keys tag kids =
    Keys tag
        (if keys < 0 then
            distinct [] kids

         else
            kids
        )


distinct : List String -> List ( String, Node ) -> List ( String, Node )
distinct seen kids =
    case kids of
        [] ->
            []

        ( k, node ) :: rest ->
            if List.member k seen then
                distinct seen rest

            else
                ( k, node ) :: distinct (k :: seen) rest


children : Int -> Int -> Int -> ( List ( String, Node ), Int )
children keys depth s =
    let
        ( n, s1 ) =
            below 13 s
    in
    many n (child keys depth) s1


child : Int -> Int -> Int -> ( ( String, Node ), Int )
child keys depth s =
    let
        ( k, s1 ) =
            genKey keys s

        ( node, s2 ) =
            genTree keys depth s1
    in
    ( ( k, node ), s2 )


many : Int -> (Int -> ( a, Int )) -> Int -> ( List a, Int )
many n gen s =
    if n <= 0 then
        ( [], s )

    else
        let
            ( x, s1 ) =
                gen s

            ( xs, s2 ) =
                many (n - 1) gen s1
        in
        ( x :: xs, s2 )


genTree : Int -> Int -> Int -> ( Node, Int )
genTree keys depth s =
    let
        ( kind, s1 ) =
            below 16 s

        ( i, s2 ) =
            below 6 s1
    in
    if kind < 4 then
        ( Txt ("t" ++ String.fromInt i), s2 )

    else if kind < 8 || depth <= 0 then
        ( El ("c" ++ String.fromInt i) i [ Txt (String.fromInt i) ], s2 )

    else if kind < 10 then
        ( LazyInt i, s2 )

    else if kind < 12 then
        let
            ( kids, s3 ) =
                children (if keys < 0 then keys else keys - modBy 100 keys + 1 + modBy 4 i) (depth - 1) s2
        in
        ( keyed keys "ol" (List.take 5 kids), s3 )

    else
        let
            ( sub, s3 ) =
                genTree keys (depth - 1) s2
        in
        if kind < 13 then
            ( LazyNode sub, s3 )

        else if kind < 14 then
            ( Mapped i sub, s3 )

        else
            let
                ( sub2, s4 ) =
                    genTree keys (depth - 1) s3
            in
            ( El "two" i [ sub, sub2 ], s4 )


change : Int -> Int -> Node -> Int -> ( Node, Int )
change keys depth node s =
    case node of
        Keys tag kids ->
            let
                ( again, s1 ) =
                    below 4 s
            in
            if again == 0 then
                let
                    ( new, s2 ) =
                        children keys depth s1
                in
                ( keyed keys tag new, s2 )

            else
                let
                    ( n, s2 ) =
                        below 4 s1

                    ( new, s3 ) =
                        edits (n + 1) keys depth kids s2
                in
                ( keyed keys tag (List.take 12 new), s3 )

        El c h (kid :: rest) ->
            let
                ( new, s1 ) =
                    change keys (depth - 1) kid s
            in
            ( El c h (new :: rest), s1 )

        LazyNode kid ->
            let
                ( new, s1 ) =
                    change keys (depth - 1) kid s
            in
            ( LazyNode new, s1 )

        Mapped i kid ->
            let
                ( new, s1 ) =
                    change keys (depth - 1) kid s

                ( j, s2 ) =
                    below 6 s1
            in
            ( Mapped (i + j // 5) new, s2 )

        _ ->
            genTree keys (depth - 1) s


edits : Int -> Int -> Int -> List ( String, Node ) -> Int -> ( List ( String, Node ), Int )
edits n keys depth kids s =
    if n <= 0 then
        ( kids, s )

    else
        let
            ( new, s1 ) =
                edit keys depth kids s
        in
        edits (n - 1) keys depth new s1


edit : Int -> Int -> List ( String, Node ) -> Int -> ( List ( String, Node ), Int )
edit keys depth kids s =
    let
        len =
            List.length kids

        ( op, s1 ) =
            below 7 s

        ( i, s2 ) =
            below (len + 1) s1

        ( j, s3 ) =
            below (len + 1) s2

        before =
            List.take i kids
    in
    case ( op, List.drop i kids ) of
        ( 0, x :: after ) ->
            ( before ++ after, s3 )

        ( 1, x :: y :: after ) ->
            ( before ++ y :: x :: after, s3 )

        ( 2, x :: after ) ->
            -- moved
            let
                rest =
                    before ++ after
            in
            ( List.take j rest ++ x :: List.drop j rest, s3 )

        ( 3, x :: after ) ->
            -- a second one with the same key and content
            ( List.take j kids ++ x :: List.drop j kids, s3 )

        ( 4, ( k, node ) :: after ) ->
            let
                ( new, s4 ) =
                    change keys (depth - 1) node s3
            in
            ( before ++ ( k, new ) :: after, s4 )

        ( 5, ( _, node ) :: after ) ->
            let
                ( k, s4 ) =
                    genKey keys s3
            in
            ( before ++ ( k, node ) :: after, s4 )

        ( _, after ) ->
            let
                ( new, s4 ) =
                    child keys depth s3
            in
            ( before ++ new :: after, s4 )
