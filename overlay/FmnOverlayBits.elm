module FmnOverlayBits exposing
    ( fmnIntAnd, fmnIntOr, fmnIntXor, fmnIntShiftLeftBy, fmnIntShiftRightBy
    )

{-| Firmiana (BITOPS): the attached functions `and`, `or`, `xor`, `shiftLeftBy` and `shiftRightBy` of `Int` in a build to
JavaScript (a build to C uses the kernels of `Bitwise64` directly). The bodies only give the types: the JavaScript output
replaces each function by the kernel of `Bitwise64` (Firmiana.JsOverlay), which computes on the 64 bit pattern of the `Int`.
-}

import Basics exposing (Int)


fmnIntAnd : Int -> Int -> Int
fmnIntAnd a _ =
    a


fmnIntOr : Int -> Int -> Int
fmnIntOr a _ =
    a


fmnIntXor : Int -> Int -> Int
fmnIntXor a _ =
    a


fmnIntShiftLeftBy : Int -> Int -> Int
fmnIntShiftLeftBy _ a =
    a


fmnIntShiftRightBy : Int -> Int -> Int
fmnIntShiftRightBy _ a =
    a


{-| not exposed: the marker of the overlay module (Firmiana.JsOverlay)
-}
fmnFmnOverlayBitsBuiltin : ()
fmnFmnOverlayBitsBuiltin =
    ()
