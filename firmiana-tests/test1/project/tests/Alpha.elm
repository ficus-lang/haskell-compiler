module Alpha exposing (..)

import Expect
import Test


second =
    Test.test "second" <| \_ -> Expect.fail "Alpha second"


first =
    Test.test "first" <| \_ -> Expect.fail "Alpha first"
