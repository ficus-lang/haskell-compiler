module Bits exposing ((&&&), (|||), (^^^), (<<<), (>>>))

{-| Firmiana (BITOPS): the bitwise operators of `.fmn` modules. A `.fmn` module has them without an import; a module `Bits` of
the project or of a package wins over this one.

`x &&& y`, `x ||| y` and `x ^^^ y` call the attached functions `and`, `or` and `xor` of the type of `x`. `x <<< n` is
`shiftLeftBy n x` and `x >>> n` is `shiftRightBy n x`. `Int`, the sized integers and any type with these attached
functions have them.
-}

import Basics exposing (Int)


infix right 7 (&&&) = fmnAnd
infix right 6 (^^^) = fmnXor
infix right 5 (|||) = fmnOr
infix left  8 (<<<) = fmnShiftLeft
infix left  8 (>>>) = fmnShiftRight


fmnAnd : a -> a -> a
    where
        a has and as andMember : a -> a -> a
fmnAnd x y =
    andMember x y


fmnOr : a -> a -> a
    where
        a has or as orMember : a -> a -> a
fmnOr x y =
    orMember x y


fmnXor : a -> a -> a
    where
        a has xor as xorMember : a -> a -> a
fmnXor x y =
    xorMember x y


fmnShiftLeft : a -> Int -> a
    where
        a has shiftLeftBy as shiftLeftMember : Int -> a -> a
fmnShiftLeft x n =
    shiftLeftMember n x


fmnShiftRight : a -> Int -> a
    where
        a has shiftRightBy as shiftRightMember : Int -> a -> a
fmnShiftRight x n =
    shiftRightMember n x
