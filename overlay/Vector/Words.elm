module Vector.Words exposing (toWord64s, fromWord64s, countBits)

{-| Firmiana (H22-8): the byte and word views of a `Vector`, and the count of its one bits. A module of its own, so that the programs
that do not import it compile no more modules than before (`Vector` is in every program; this one and the Word8 and Word64 modules it
needs only in those that import it). Each function is the kernel `elm/core:Vector.<name>` (Firmiana.Mono.VecView, runtime/fmn_vector_view.h,
runtime/fmn_vector_view.js); the bodies only give the types.

-}

import Vector exposing (Vector)
import Word64 exposing (Word64)
import Word8 exposing (Word8)


{-| The bytes as 64 bit words, `ceil (length / 8)` of them: byte `i` is bits `8 * (i mod 8)` and up of word `i // 8` (little endian),
and the bytes of the last word past the end are 0. The vector is consumed: one that has one owner is changed in place (nothing is
copied), a shared one is copied. `fromWord64s` is the way back.
-}
toWord64s : Vector Word8 -> Vector Word64
toWord64s v =
    toWord64s v


{-| The first `n` bytes of the words (the byte order of `toWord64s`); `n` is clamped to 0 .. `8 * length`. In place when the vector
has one owner, as `toWord64s`.
-}
fromWord64s : Int -> Vector Word64 -> Vector Word8
fromWord64s n v =
    fromWord64s n v


{-| The number of one bits in the elements: of the 64 bits of each `Int`, the 8 of each `Word8`, one for each `True`; meant for vectors
of `Int`, `Bool` and the sized integers.
-}
countBits : Vector a -> Int
countBits v =
    countBits v
