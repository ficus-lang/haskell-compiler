module Main exposing (main)

-- The packages' types with one constructor of one argument, through their own code, their kernels and the C text the compiler writes:
-- Set (its C helpers read the Dict), Random.Generator, Parser, Url.Parser, Bytes.Decode.Decoder (the overlay's wrap and unwrap
-- kernels). Time.Posix stays boxed: the runtime makes it.
-- ERASED elm/core:Set.Set elm/random:Random.Generator elm/parser:Parser.Advanced.Parser elm/url:Url.Parser.Parser elm/bytes:Bytes.Decode.Decoder Id Celsius
-- BOXED elm/time:Time.Posix elm/core:Elm.JsArray.JsArray

import Array
import Bytes
import Bytes.Decode as BD
import Bytes.Encode as BE
import Dict
import Json.Decode as D
import Json.Encode as E
import Parser exposing ((|.), (|=), Parser)
import Random
import Set
import Time
import Url
import Url.Parser as UP exposing ((</>), (<?>))
import Url.Parser.Query as Q


type Id a
    = Id a


type Celsius
    = Celsius Float


type Route
    = Home
    | Post Int (Maybe String)


set : Set.Set Int
set =
    Set.fromList [ 5, 1, 4, 1, 3 ]


expr : Parser Int
expr =
    Parser.succeed (\a rest -> a + List.sum rest)
        |= Parser.int
        |= Parser.loop [] step


step : List Int -> Parser (Parser.Step (List Int) (List Int))
step acc =
    Parser.oneOf
        [ Parser.succeed (\n -> Parser.Loop (n :: acc))
            |. Parser.spaces
            |. Parser.symbol "+"
            |. Parser.spaces
            |= Parser.int
        , Parser.succeed (Parser.Done acc)
        ]


route : UP.Parser (Route -> a) a
route =
    UP.oneOf
        [ UP.map Home UP.top
        , UP.map Post (UP.s "post" </> UP.int <?> Q.string "q")
        ]


celsius : D.Decoder Celsius
celsius =
    D.map Celsius (D.field "t" D.float)


bytes : Bytes.Bytes
bytes =
    BE.encode (BE.sequence [ BE.unsignedInt8 3, BE.unsignedInt16 Bytes.BE 515, BE.float64 Bytes.LE 2.5, BE.string "end" ])


triple : BD.Decoder ( Int, Int, ( Float, String ) )
triple =
    BD.map3 (\a b c -> ( a, b, c ))
        BD.unsignedInt8
        (BD.unsignedInt16 Bytes.BE)
        (BD.map2 Tuple.pair (BD.float64 Bytes.LE) (BD.string 3))


counted : BD.Decoder (List Int)
counted =
    BD.unsignedInt8
        |> BD.andThen
            (\n ->
                BD.loop ( n, [] )
                    (\( k, acc ) ->
                        if k <= 0 then
                            BD.succeed (BD.Done (List.reverse acc))

                        else
                            BD.map (\x -> BD.Loop ( k - 1, x :: acc )) BD.unsignedInt8
                    )
            )


out : List String
out =
    [ Debug.toString set
    , Debug.toString (Set.toList (Set.map (\x -> x // 2) set))
    , Debug.toString (Set.union set (Set.fromList [ 9, 8 ]) == Set.fromList [ 1, 3, 4, 5, 8, 9 ])
    , Debug.toString ( Set.member 4 set, Set.size (Set.remove 4 set), Set.foldr (::) [] set )
    , Debug.toString (Set.partition (\x -> x > 3) set)
    , Debug.toString (Dict.fromList [ ( "k", Set.fromList [ 'b', 'a' ] ) ])
    , Debug.toString (Set.fromList [ ( 1, "b" ), ( 1, "a" ) ])
    , Debug.toString (Array.map Id (Array.initialize 40 identity) |> Array.get 35)
    , Debug.toString (Array.foldl (\(Id a) s -> a + s) 0 (Array.push (Id 7) (Array.map Id (Array.initialize 70 identity))))
    , Debug.toString (Tuple.first (Random.step (Random.list 5 (Random.int 1 100)) (Random.initialSeed 42)))
    , Debug.toString (Tuple.first (Random.step (Random.map Id (Random.pair (Random.float 0 1) (Random.uniform 'a' [ 'b', 'c' ]))) (Random.initialSeed 7)))
    , Debug.toString (Tuple.first (Random.step (Random.andThen (\n -> Random.map Celsius (Random.constant (toFloat n))) (Random.int 1 6)) (Random.initialSeed 3)))
    , Debug.toString (Time.millisToPosix 1234)
    , Debug.toString ( Time.posixToMillis (Time.millisToPosix 99), Time.toYear Time.utc (Time.millisToPosix 1700000000000) )
    , Debug.toString (Id (Time.millisToPosix 5) == Id (Time.millisToPosix 5))
    , Debug.toString (Parser.run expr "1 + 22 + 333")
    , Debug.toString (Parser.run expr "1 + x")
    , Debug.toString (Parser.run (Parser.map Id (Parser.getChompedString (Parser.chompWhile Char.isAlpha))) "abc1")
    , Debug.toString (List.map (Url.fromString >> Maybe.andThen (UP.parse route)) [ "https://e.org/", "https://e.org/post/12?q=x", "https://e.org/no" ])
    , Debug.toString (D.decodeString celsius "{\"t\":21.5}")
    , Debug.toString (D.decodeString (D.list celsius) "[{\"t\":1},{\"t\":2}]")
    , Debug.toString (D.decodeString (D.map Id (D.oneOf [ D.map Just D.int, D.null Nothing ])) "null")
    , E.encode 0 (E.list (\(Celsius t) -> E.float t) [ Celsius 1, Celsius 2.5 ])
    , E.encode 0 (E.set E.int set)
    , Debug.toString (BD.decode triple bytes)
    , Debug.toString (BD.decode (BD.map Id counted) (BE.encode (BE.sequence (List.map BE.unsignedInt8 [ 3, 10, 20, 30 ]))))
    , Debug.toString (BD.decode counted (BE.encode (BE.unsignedInt8 2)))
    , Debug.toString (BD.decode (BD.map Celsius BD.fail) bytes)
    ]


main : Program () () ()
main =
    Platform.worker
        { init =
            \_ ->
                let
                    _ =
                        List.map (Debug.log "out") out
                in
                ( (), Cmd.none )
        , update = \_ model -> ( model, Cmd.none )
        , subscriptions = \_ -> Sub.none
        }
