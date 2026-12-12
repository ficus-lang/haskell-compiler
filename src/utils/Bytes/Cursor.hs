{-# LANGUAGE ExtendedLiterals, MagicHash, UnliftedNewtypes #-}
-- | Kernel (T5-A2): a position in a byte buffer and the packed row/column cursor. Both are unlifted newtypes, so a
-- module can hold them and pass them on without MagicHash; everything that looks inside is here. All of it is INLINE:
-- the code is the same as the primitive operations written in place.
module Bytes.Cursor
  ( Pos(..)
  , plus
  , minus
  , byteAt
  , eqIndex, neIndex
  , eqAddr, ltAddr, leAddr, notLtAddr, ltAddrOff
  --
  , Cursor(..)
  , toWord64
  , fromWord64
  , slide
  , back
  , newline
  , toRow
  , toCol
  , eqCursor
  , compareCursor
  )
  where


import GHC.Exts (Int(I#), isTrue#)
import GHC.Prim
import GHC.Word (Word(W#), Word8(W8#), Word64(W64#))



-- POSITION IN A BUFFER


-- the buffer is kept alive by whoever hands out positions into it
newtype Pos = Pos Addr#


{-# INLINE plus #-}
plus :: Pos -> Int -> Pos
plus (Pos p) (I# n) =
  Pos (plusAddr# p n)


{-# INLINE minus #-}
minus :: Pos -> Pos -> Int
minus (Pos p) (Pos q) =
  I# (minusAddr# p q)


{-# INLINE byteAt #-}
byteAt :: Pos -> Int -> Word8
byteAt (Pos p) (I# i) =
  W8# (indexWord8OffAddr# p i)


{-# INLINE eqIndex #-}
{-# INLINE neIndex #-}
eqIndex :: Pos -> Int -> Word8 -> Bool
neIndex :: Pos -> Int -> Word8 -> Bool
eqIndex (Pos p) (I# o) (W8# w) = isTrue# (eqWord8# (indexWord8OffAddr# p o) w)
neIndex (Pos p) (I# o) (W8# w) = isTrue# (neWord8# (indexWord8OffAddr# p o) w)


{-# INLINE eqAddr #-}
{-# INLINE ltAddr #-}
{-# INLINE leAddr #-}
{-# INLINE notLtAddr #-}

eqAddr :: Pos -> Pos -> Bool
ltAddr :: Pos -> Pos -> Bool
leAddr :: Pos -> Pos -> Bool
notLtAddr :: Pos -> Pos -> Bool

eqAddr (Pos p) (Pos end) = isTrue# (eqAddr# p end)
ltAddr (Pos p) (Pos end) = isTrue# (ltAddr# p end)
leAddr (Pos p) (Pos end) = isTrue# (leAddr# p end)
notLtAddr (Pos p) (Pos end) = isTrue# (geAddr# p end)


{-# INLINE ltAddrOff #-}
ltAddrOff :: Pos -> Int -> Pos -> Bool
ltAddrOff (Pos p) (I# off) (Pos end) =
  isTrue# (ltAddr# (plusAddr# p off) end)



-- CURSOR
--
-- A row and a column, packed: see Reporting.Annotation. A column offset is a plain Word64.


newtype Cursor = Cursor Word64#


{-# INLINE toWord64 #-}
toWord64 :: Cursor -> Word64
toWord64 (Cursor c) =
  W64# c


{-# INLINE fromWord64 #-}
fromWord64 :: Word64 -> Cursor
fromWord64 (W64# c) =
  Cursor c


{-# INLINE slide #-}
slide :: Cursor -> Word64 -> Cursor
slide (Cursor c) (W64# off) =
  Cursor (plusWord64# c off)


-- | the cursor a number of columns before, or (as a number) the columns between two cursors of a line
{-# INLINE back #-}
back :: Cursor -> Word64 -> Cursor
back (Cursor c) (W64# off) =
  Cursor (subWord64# c off)


{-# INLINE newline #-}
newline :: Cursor -> Cursor
newline (Cursor c) =
  Cursor
    (and64#
      (plusWord64# c 0x100000000#Word64)
      0xFFFFFFFF00000000#Word64)


{-# INLINE toRow #-}
toRow :: Cursor -> Word64
toRow (Cursor c) =
  W64# (uncheckedShiftRL64# c 32#)


{-# INLINE toCol #-}
toCol :: Cursor -> Word
toCol (Cursor c) =
  W# (narrow32Word# (word64ToWord# c))


{-# INLINE eqCursor #-}
eqCursor :: Cursor -> Cursor -> Bool
eqCursor (Cursor x) (Cursor y) =
  isTrue# (eqWord64# x y)


{-# INLINE compareCursor #-}
compareCursor :: Cursor -> Cursor -> Ordering
compareCursor (Cursor x) (Cursor y)
  | isTrue# (ltWord64# x y) = LT
  | isTrue# (gtWord64# x y) = GT
  | otherwise               = EQ
