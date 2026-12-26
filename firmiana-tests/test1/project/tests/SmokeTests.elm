module SmokeTests exposing (..)

import Expect
import Fuzz
import Lib
import Test exposing (..)


helper : Int
helper =
    3


suite : Test
suite =
    describe "double"
        [ test "pass" <| \_ -> Expect.equal 6 (Lib.double helper)
        , test "fail ints" <| \_ -> Expect.equal 7 (Lib.double helper)
        , test "fail records" <| \_ -> Expect.equal { a = 1, b = "hello" } { a = 2, b = "hellp" }
        , test "fail list" <| \_ -> Expect.equalLists [ 1, 2, 3 ] [ 1, 5, 3 ]
        , test "less" <| \_ -> 3 |> Expect.lessThan 2
        , test "float" <| \_ -> 0.1 + 0.2 |> Expect.within (Expect.Absolute 1.0e-20) 0.3
        , todo "later"
        , fuzz Fuzz.int "ints" <| \n -> Expect.lessThan 500 n
        , fuzz2 (Fuzz.list Fuzz.string) Fuzz.float "two" <| \l f -> Expect.equal True (List.length l < 3 || f < 0)
        ]


other : Test
other =
    test "passes too" <| \_ -> Expect.pass


{-| the generated values, which the seed decides: the stream is elm-test's
-}
stream : Test
stream =
    describe "stream"
        [ logged "int" Fuzz.int
        , logged "range" (Fuzz.intRange 0 1024)
        , logged "list" (Fuzz.list (Fuzz.intRange 0 9))
        , logged "float" Fuzz.float
        , logged "choice" (Fuzz.oneOfValues [ 'a', 'b', 'c' ])
        ]


logged name fuzzer =
    fuzz fuzzer name <|
        \v ->
            let
                _ =
                    Debug.log name v
            in
            Expect.pass
