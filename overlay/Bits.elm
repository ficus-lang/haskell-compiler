module Bits exposing ((&&&), (|||), (^^^), (<<<), (>>>))

{-| Ficus (BITOPS): the bitwise operators of `.fic` modules. A `.fic` module has them without an import; a module `Bits` of
the project or of a package wins over this one.

`x &&& y`, `x ||| y` and `x ^^^ y` call the attached functions `and`, `or` and `xor` of the type of `x`. `x <<< n` is
`shiftLeftBy n x` and `x >>> n` is `shiftRightBy n x`. `Int`, the sized integers and any type with these attached
functions have them.
-}

import Basics exposing (Int)


infix right 7 (&&&) = ficAnd
infix right 6 (^^^) = ficXor
infix right 5 (|||) = ficOr
infix left  8 (<<<) = ficShiftLeft
infix left  8 (>>>) = ficShiftRight


ficAnd : a -> a -> a
    where
        a has and as andMember : a -> a -> a
ficAnd x y =
    andMember x y


ficOr : a -> a -> a
    where
        a has or as orMember : a -> a -> a
ficOr x y =
    orMember x y


ficXor : a -> a -> a
    where
        a has xor as xorMember : a -> a -> a
ficXor x y =
    xorMember x y


ficShiftLeft : a -> Int -> a
    where
        a has shiftLeftBy as shiftLeftMember : Int -> a -> a
ficShiftLeft x n =
    shiftLeftMember n x


ficShiftRight : a -> Int -> a
    where
        a has shiftRightBy as shiftRightMember : Int -> a -> a
ficShiftRight x n =
    shiftRightMember n x
