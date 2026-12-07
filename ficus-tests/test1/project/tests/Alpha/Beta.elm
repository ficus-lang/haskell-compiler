module Alpha.Beta exposing (..)

import Expect
import Test


second =
    Test.test "second" <| \_ -> Expect.fail "Alpha.Beta second"


first =
    Test.test "first" <| \_ -> Expect.fail "Alpha.Beta first"
