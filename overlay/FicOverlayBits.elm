module FicOverlayBits exposing
    ( ficIntAnd, ficIntOr, ficIntXor, ficIntShiftLeftBy, ficIntShiftRightBy
    )

{-| Ficus (BITOPS): the attached functions `and`, `or`, `xor`, `shiftLeftBy` and `shiftRightBy` of `Int` in a build to
JavaScript (a build to C uses the kernels of `Bitwise64` directly). The bodies only give the types: the JavaScript output
replaces each function by the kernel of `Bitwise64` (Ficus.JsOverlay), which computes on the 64 bit pattern of the `Int`.
-}

import Basics exposing (Int)


ficIntAnd : Int -> Int -> Int
ficIntAnd a _ =
    a


ficIntOr : Int -> Int -> Int
ficIntOr a _ =
    a


ficIntXor : Int -> Int -> Int
ficIntXor a _ =
    a


ficIntShiftLeftBy : Int -> Int -> Int
ficIntShiftLeftBy _ a =
    a


ficIntShiftRightBy : Int -> Int -> Int
ficIntShiftRightBy _ a =
    a


{-| not exposed: the marker of the overlay module (Ficus.JsOverlay)
-}
ficFicOverlayBitsBuiltin : ()
ficFicOverlayBitsBuiltin =
    ()
