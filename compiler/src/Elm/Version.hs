{-# LANGUAGE BangPatterns, BinaryLiterals, TemplateHaskell, UnboxedTuples #-}
module Elm.Version
  ( Version
  , toVersion
  , fromVersion
  --
  , one
  , max
  --
  , compiler
  , bumpPatch
  , bumpMinor
  , bumpMajor
  , toChars
  --
  , decoder
  , encode
  --
  , parser
  , fromChars
  --
  , eVersion, dVersion
  )
  where


import Prelude hiding (max)
import qualified Data.Version as Version
import qualified Data.Char as Char
import Data.Bits ((.&.), (.|.), unsafeShiftL, unsafeShiftR)
import GHC.Word (Word8, Word32, Word64)
import qualified Paths_elm

import qualified Bytes.Decode as D
import qualified Bytes.Encode as E
import qualified Crash

import qualified Json.Decode as JD
import qualified Json.Encode as JE
import qualified Parse.Primitives as P
import qualified Reporting.Annotation as A



-- VERSION
--
-- 21-bits for major and minor (2^21 = 2M)
-- 22-bits for patch (2^22 = 4M)


newtype Version = Version Word64
  deriving (Eq, Ord)


toVersion :: Word32 -> Word32 -> Word32 -> Version
toVersion major minor patch =
  Version $
    unsafeShiftL (fromIntegral major) 43
    .|.
    unsafeShiftL (0b111111111111111111111 .&. fromIntegral minor) 22
    .|.
    (0b1111111111111111111111 .&. fromIntegral patch)


fromVersion :: Version -> (Word32 -> Word32 -> Word32 -> r) -> r
fromVersion (Version vsn) cont =
  cont
    (fromIntegral (unsafeShiftR vsn 43                             ))
    (fromIntegral (unsafeShiftR vsn 22 .&. 0b111111111111111111111 ))
    (fromIntegral (             vsn    .&. 0b1111111111111111111111))



-- COMMON VERSIONS


one :: Version
one =
  toVersion 1 0 0


max :: Version
max =
  toVersion maxBound 0 0



-- COMPILER VERSION


compiler :: Version
compiler =
  case map fromIntegral (Version.versionBranch Paths_elm.version) of
    [x,y,z] -> toVersion x y z
    [x,y]   -> toVersion x y 0
    [x]     -> toVersion x 0 0
    _       -> $(Crash.crash 'compiler) "could not detect compiler version from cabal file"



-- BUMP


bumpPatch :: Version -> Version
bumpPatch (Version vsn) =
  Version (vsn + 1)


bumpMinor :: Version -> Version
bumpMinor (Version vsn) =
  Version $
    (vsn .&. 0b1111111111111111111111111111111111111111110000000000000000000000) + 0b10000000000000000000000


bumpMajor :: Version -> Version
bumpMajor (Version vsn) =
  Version $
    (vsn .&. 0b1111111111111111111110000000000000000000000000000000000000000000) + 0b10000000000000000000000000000000000000000000



-- TO CHARS


toChars :: Version -> [Char]
toChars vsn =
  fromVersion vsn $ \major minor patch ->
    show major ++ '.' : show minor ++ '.' : show patch



-- JSON


decoder :: JD.Decoder A.Position Version
decoder =
  JD.customString parser A.Position


encode :: Version -> JE.Value
encode version =
  JE.chars (toChars version)



-- BINARY


dVersion :: D.Decoder Version
dVersion =
  do  word <- D.u8
      if word == 255
        then
          do  x <- D.u16
              y <- D.u16
              z <- D.u16
              pure $ toVersion (fromIntegral x) (fromIntegral y) (fromIntegral z)
        else
          do  minor <- D.u8
              patch <- D.u8
              return (toVersion (fromIntegral word) (fromIntegral minor) (fromIntegral patch))


eVersion :: Version -> E.Builder
eVersion vsn =
  fromVersion vsn $ \major minor patch ->
    if major < 255 && minor < 256 && patch < 256
    then E.u8 (fromIntegral major) <> E.u8 (fromIntegral minor) <> E.u8 (fromIntegral patch)
    else E.u8 255 <> E.u16 (fromIntegral major) <> E.u16 (fromIntegral minor) <> E.u16 (fromIntegral patch)



-- PARSER


parser :: P.Parser A.Position Version
parser =
  do  major <- numberParser
      P.word1 0x2E {-.-} A.Position
      minor <- numberParser
      P.word1 0x2E {-.-} A.Position
      patch <- numberParser
      return (toVersion major minor patch)


numberParser :: P.Parser A.Position Word32
numberParser =
  P.Parser $ \_ (P.State pos end indent cur modes) ->
    if P.notLtAddr pos end then
      P.eerr cur A.Position
    else
      let !word = P.byteAt pos 0 in
      if word == 0x30 {-0-} then

        let
          !newState = P.State (P.plus pos 1) end indent (P.slide cur 1) modes
        in
        P.cok 0 newState

      else if isDigit word then

        let
          !(# total, newPos #) = chompWord32 (P.plus pos 1) end (fromIntegral (word - 0x30))
          !newState = P.State newPos end indent (P.slide cur (fromIntegral (P.minus newPos pos))) modes
        in
        P.cok total newState

      else
        P.eerr cur A.Position


chompWord32 :: P.Pos -> P.Pos -> Word32 -> (# Word32, P.Pos #)
chompWord32 pos end total =
  if P.notLtAddr pos end then
    (# total, pos #)
  else
    let !word = P.byteAt pos 0 in
    if isDigit word then
      chompWord32 (P.plus pos 1) end (10 * total + fromIntegral (word - 0x30))
    else
      (# total, pos #)


isDigit :: Word8 -> Bool
isDigit word =
  0x30 {-0-} <= word && word <= 0x39 {-9-}



-- FROM CHARS


-- | WIN-D4a: what `parser` makes of the whole text, for an argument of the command line: without IO, so that the translated compiler
-- (firmiana-tools/t5) has it too
fromChars :: String -> Maybe Version
fromChars chars =
  case numberFrom chars of
    Just (major, '.' : afterMajor) ->
      case numberFrom afterMajor of
        Just (minor, '.' : afterMinor) ->
          case numberFrom afterMinor of
            Just (patch, "") -> Just (toVersion major minor patch)
            _ -> Nothing

        _ -> Nothing

    _ -> Nothing


numberFrom :: String -> Maybe (Word32, String)
numberFrom chars =
  case chars of
    '0' : rest -> Just (0, rest)
    char : _ | Char.isDigit char -> Just (digitsFrom 0 chars)
    _ -> Nothing


digitsFrom :: Word32 -> String -> (Word32, String)
digitsFrom total chars =
  case chars of
    char : rest | Char.isDigit char -> digitsFrom (10 * total + fromIntegral (Char.ord char - 0x30)) rest
    _ -> (total, chars)
