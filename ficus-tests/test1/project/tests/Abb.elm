module Abb exposing (..)

import Expect
import Test


second =
    Test.test "second" <| \_ -> Expect.fail "Abb second"


first =
    Test.test "first" <| \_ -> Expect.fail "Abb first"
