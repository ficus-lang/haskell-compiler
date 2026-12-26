module AlphaZ exposing (..)

import Expect
import Test


second =
    Test.test "second" <| \_ -> Expect.fail "AlphaZ second"


first =
    Test.test "first" <| \_ -> Expect.fail "AlphaZ first"
