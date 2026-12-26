module ABc exposing (..)

import Expect
import Test


second =
    Test.test "second" <| \_ -> Expect.fail "ABc second"


first =
    Test.test "first" <| \_ -> Expect.fail "ABc first"
