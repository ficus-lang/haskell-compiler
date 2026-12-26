module Reporting.Annotation
  ( Located(..)
  , Position(..)
  , Region(..)
  , region
  , traverse
  , toValue
  , merge
  , at
  , toRowCol
  , toEditorRowCol
  , startLine
  , toRow
  , toCol
  , toRegion
  , mergeRegions
  , zero
  --
  , eRegion, dRegion
  )
  where


import Prelude hiding (traverse)
import GHC.Word (Word64)

import qualified Bytes.Cursor as C
import qualified Bytes.Decode as D
import qualified Bytes.Encode as E



-- LOCATED


data Located a =
  At Region a  -- PERF see if unpacking region is helpful
  deriving (Eq, Ord)


instance Functor Located where
  fmap f (At r a) =
    At r (f a)


traverse :: (Functor f) => (a -> f b) -> Located a -> f (Located b)
traverse func (At r value) =
  At r <$> func value


toValue :: Located a -> a
toValue (At _ value) =
  value


merge :: Located a -> Located b -> value -> Located value
merge (At r1 _) (At r2 _) value =
  At (mergeRegions r1 r2) value



-- POSITION
--
-- GHC represents Word8 through Word64 as a 64-bit value, so here we get a bit
-- of extra memory density by packing two Word32 into one Word64.
--
-- It is stored as (y,x) so (pos + 1) increments x, and (pos + 0x100000000)
-- increments y. The initial value is (0,0) so conversion is needed to get
-- "editor coordinates" which start at (1,1)


data Position = Position C.Cursor


at :: Position -> Position -> a -> Located a
at (Position start) (Position end) a =
  At (Region start end) a


{-# INLINE toRowCol #-}
toRowCol :: C.Cursor -> (Int, Int)
toRowCol pos =
  ( fromIntegral (toRow pos)
  , fromIntegral (toCol pos)
  )


-- Editor coordinates start at (1,1); the packed representation starts at (0,0).
-- Anything that leaves the compiler for a human or a tool must go through this,
-- not through toRowCol.
{-# INLINE toEditorRowCol #-}
toEditorRowCol :: C.Cursor -> (Int, Int)
toEditorRowCol pos =
  ( fromIntegral (toRow pos) + 1
  , fromIntegral (toCol pos) + 1
  )


-- | Firmiana (A5c): the line (from 1) where a region starts, for messages that point at another place in words
startLine :: Region -> Int
startLine (Region start _) =
  fst (toEditorRowCol start)


{-# INLINE toRow #-}
toRow :: C.Cursor -> Word64
toRow =
  C.toRow


{-# INLINE toCol #-}
toCol :: C.Cursor -> Word
toCol =
  C.toCol


instance Eq Position where
  (==) (Position x) (Position y) = C.eqCursor x y

instance Ord Position where
  compare (Position x) (Position y) = C.compareCursor x y




-- REGION


data Region =
  Region C.Cursor C.Cursor


{-# INLINE region #-}
region :: Position -> Position -> Region
region (Position s) (Position e) =
  Region s e


toRegion :: Located a -> Region
toRegion (At r _) =
  r


mergeRegions :: Region -> Region -> Region
mergeRegions (Region start _) (Region _ end) =
  Region start end


zero :: Region
zero =
  Region (C.fromWord64 0) (C.fromWord64 0)


instance Eq Region where
  (==) (Region s e) (Region s' e') =
    C.eqCursor s s' &&
    C.eqCursor e e'


instance Ord Region where
  compare (Region s e) (Region s' e') =
    case C.compareCursor s s' of
      EQ -> C.compareCursor e e'
      order -> order


dRegion :: D.Decoder Region
dRegion =
  do  s <- D.u64
      e <- D.u64
      pure $ Region (C.fromWord64 s) (C.fromWord64 e)


eRegion :: Region -> E.Builder
eRegion (Region s e) =
  E.u64 (C.toWord64 s) <> E.u64 (C.toWord64 e)
