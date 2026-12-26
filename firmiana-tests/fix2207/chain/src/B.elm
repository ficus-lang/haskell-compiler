module B exposing (bg)

import A


bg y =
    A.g ( y, A.f y )
