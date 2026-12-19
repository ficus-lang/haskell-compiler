module Lsp.Index
  ( Range(..)
  , Target(..)
  , Spot(..)
  , Index(..)
  , encode
  , decoder
  , rangeOf
  )
  where

-- L2 (docs/notes/L2.md): what the check child writes for one module and the server keeps: the module's source, its definitions and
-- the spots that hover and definition answer from. In the Binary format of the compiler (Bytes), which both compilers share.

import qualified Data.ByteString.Builder as B
import qualified Data.ByteString.UTF8 as BU

import qualified Bytes.Decode as D
import qualified Bytes.Encode as E
import qualified Reporting.Annotation as A


-- | lines and columns from 1, columns in code points, as the compiler has them
data Range =
  Range Int Int Int Int


rangeOf :: A.Region -> Range
rangeOf (A.Region start end) =
  let
    (sr, sc) = A.toEditorRowCol start
    (er, ec) = A.toEditorRowCol end
  in
  Range sr sc er ec


-- | where a name is defined: in this module, or by name in a module named `h` (the child's canonical module, then its file)
data Target h
  = Here Range
  | There h [Char]
  | NoTarget


-- | a name in the source: what to show for it and where it goes
data Spot h =
  Spot
    { _range :: Range
    , _label :: [Char]                  -- the name as hover shows it
    , _type :: Maybe [Char]             -- printed by the compiler's type printer
    , _target :: Target h
    }


data Index =
  Index
    { _path :: [Char]                   -- the source file
    , _source :: [Char]                 -- the text the index was made from
    , _defs :: [([Char], Range)]        -- the definitions of the module, by name
    , _spots :: [Spot [Char]]
    }



-- BINARY


encode :: Index -> B.Builder
encode (Index path source defs spots) =
  eString path <> eString source <> E.list32 eDef defs <> E.list32 eSpot spots


decoder :: D.Decoder Index
decoder =
  D.map4 Index dString dString (D.list32 dDef) (D.list32 dSpot)


eString :: [Char] -> B.Builder
eString s =
  E.byteString64 (BU.fromString s)


dString :: D.Decoder [Char]
dString =
  fmap BU.toString D.byteString64


eRange :: Range -> B.Builder
eRange (Range a b c d) =
  E.u32 (fromIntegral a) <> E.u32 (fromIntegral b) <> E.u32 (fromIntegral c) <> E.u32 (fromIntegral d)


dRange :: D.Decoder Range
dRange =
  D.map4 (\a b c d -> Range (fromIntegral a) (fromIntegral b) (fromIntegral c) (fromIntegral d)) D.u32 D.u32 D.u32 D.u32


eDef :: ([Char], Range) -> B.Builder
eDef (name, range) =
  eString name <> eRange range


dDef :: D.Decoder ([Char], Range)
dDef =
  D.map2 (,) dString dRange


eSpot :: Spot [Char] -> B.Builder
eSpot (Spot range label tipe target) =
  eRange range <> eString label <> E.maybe eString tipe <> eTarget target


dSpot :: D.Decoder (Spot [Char])
dSpot =
  D.map4 Spot dRange dString (D.maybe dString) dTarget


eTarget :: Target [Char] -> B.Builder
eTarget target =
  case target of
    Here range -> E.u8 0 <> eRange range
    There path name -> E.u8 1 <> eString path <> eString name
    NoTarget -> E.u8 2


dTarget :: D.Decoder (Target [Char])
dTarget =
  do  tag <- D.u8
      case tag of
        0 -> fmap Here dRange
        1 -> D.map2 There dString dString
        _ -> return NoTarget
