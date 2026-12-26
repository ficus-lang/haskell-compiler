{-# LANGUAGE BangPatterns, QuasiQuotes, UnboxedTuples, UnliftedDatatypes #-}
module Parse.String
  ( string
  , character
  )
  where


import qualified Data.List as List
import qualified Data.Utf8 as Utf8
import Data.Bits ((.&.), (.|.), unsafeShiftL)
import GHC.Base (UnliftedType)
import GHC.Word (Word8)

import qualified Literals

import qualified Elm.String as ES
import Parse.Primitives (Parser, Cursor, slide, newline, ltAddr, leAddr, notLtAddr, eqAddr, eqIndex, neIndex)
import qualified Firmiana.Flags as Flags
import qualified Parse.ElmStrict as ElmStrict
import qualified Parse.Number as Number
import qualified Parse.Primitives as P
import qualified Parse.StringLayout as StringLayout
import qualified Reporting.Error.Syntax as E



-- CHARACTER


character :: (Cursor -> x) -> (E.Char -> Cursor -> x) -> Parser x Int     -- the code point: a lone surrogate is one too (T5-src2)
character toExpectation toError =
  P.Parser $ \_ (P.State pos end indent cur modes) ->
    if notLtAddr pos end || neIndex pos 0 0x27 {-'-} then
      P.eerr cur toExpectation

    else
      case chompChar (P.plus pos 1) end (slide cur 1) of
        Good newPos newCur numChars latestChar ->
          case numChars of
            1 ->
              do  let !newState = P.State newPos end indent newCur modes
                  P.cok latestChar newState

            _ ->
              P.cerr cur (toError (E.CharNotString (P.toWord64 newCur - P.toWord64 cur)))

        CharEscape  c e -> P.cerr c (toError (E.CharEscape e))
        CharEndless c   -> P.cerr c (toError E.CharEndless)
        CharNotUtf8 c   -> P.cerr c (toError E.CharNotUtf8)



-- CHOMP CHAR


type CharResult :: UnliftedType
data CharResult
  = Good P.Pos Cursor {-# UNPACK #-} !Int {-# UNPACK #-} !Int
  | CharEscape  Cursor E.Escape
  | CharEndless Cursor
  | CharNotUtf8 Cursor


chompChar :: P.Pos -> P.Pos -> Cursor -> CharResult
chompChar start end cursor0 =
    loop start cursor0 0 placeholder
  where
    loop pos cur numChars latestChar =
      if ltAddr pos end
      then
        case P.byteAt pos 0 of
          w
            | w < 0x80 -> loop1 w
            | w < 0xC0 -> CharNotUtf8 cur
            | w < 0xE0 -> loopN (char2 pos end w)
            | w < 0xF0 -> loopN (char3 pos end w)
            | w < 0xF8 -> loopN (char4 pos end w)
            | otherwise                       -> CharNotUtf8 cur
      else
        CharEndless cur
      where
        loop1 w =
          case w of
            0x27 {-'-}  -> Good (P.plus pos 1) (slide cur 1) numChars latestChar
            0x0A {-\n-} -> CharEndless cur
            0x5C {-\-}  ->
              case eatEscape (P.plus pos 1) end cur of
                EscapeUnicode delta code ->
                  loop (P.plus pos delta) (slide cur (fromIntegral delta)) (numChars + 1) code

                EscapeProblem c badEscape ->
                  CharEscape c badEscape

                EscapeEndOfFile ->
                  CharEndless cur

            _ ->
              loop (P.plus pos 1) (slide cur 1) (numChars + 1) (fromIntegral w)

        loopN (# newPos, char #) =
          if ltAddr pos newPos
          then loop newPos (slide cur 1) (numChars + 1) char
          else CharNotUtf8 cur


placeholder :: Int
placeholder =
  0xFFFD {- replacement character -}



-- STRINGS


string :: (Cursor -> x) -> (E.String -> Cursor -> x) -> Parser x ES.String
string toExpectation toError =
  P.Parser $ \_ (P.State pos end indent cur modes) ->
    if isDoubleQuote pos end then
      let
        !pos1 = P.plus pos 1
        !pos2 = P.plus pos 2
        multi = isDoubleQuote pos1 end && isDoubleQuote pos2 end
      in
      case
        if isDoubleQuote pos1 end then
          if isDoubleQuote pos2 end
          then multiString pos end cur
          else Ok pos2 (slide cur 2) Utf8.empty
        else
          singleString pos1 end (slide cur 1)
      of
        Ok newPos newCur0 utf8 ->
          do  -- Firmiana track E4: the layout after a multi-line string; (fix/elm-strict) Elm's column in the Elm mode
              let !elm = not multi || ElmStrict.isStrict modes
              let !newCur = if elm then newCur0 else StringLayout.afterMultiline cur newCur0
              let !newState = P.State newPos end indent newCur modes
              P.cok utf8 newState

        Err c x ->
          P.cerr c (toError x)

    else
      P.eerr cur toExpectation


{-# INLINE isDoubleQuote #-}
isDoubleQuote :: P.Pos -> P.Pos -> Bool
isDoubleQuote pos end =
  ltAddr pos end && eqIndex pos 0 0x22 {-"-}



-- STRING HELPERS


type StringResult :: UnliftedType
data StringResult
  = Ok P.Pos Cursor !ES.String
  | Err Cursor E.String


finalize :: P.Pos -> P.Pos -> [ES.Chunk] -> ES.String
finalize start end revChunks =
  ES.fromChunks $ List.reverse $
    if eqAddr start end
    then revChunks
    else ES.Slice start (P.minus end start) : revChunks


addEscape :: ES.Chunk -> P.Pos -> P.Pos -> [ES.Chunk] -> [ES.Chunk]
addEscape chunk start end revChunks =
  if eqAddr start end
  then chunk : revChunks
  else chunk : ES.Slice start (P.minus end start) : revChunks



-- SINGLE STRINGS


singleString :: P.Pos -> P.Pos -> Cursor -> StringResult
singleString start end cursor0 =
    loop start cursor0 0 start []
  where
    loop pos cur state chunk0 revChunks =
      if ltAddr pos end
      then
        let
          !w = P.byteAt pos 0
        in
        case Literals.next string_fsm w state of
          0 ->
            loop (P.plus pos 1) (slide cur 1) 0 chunk0 revChunks

          117 ->
            case w of
              0x22 {-"-} ->
                Ok (P.plus pos 1) (slide cur 1) $
                  finalize chunk0 pos revChunks

              0x27 {-'-} ->
                let !newPos = P.plus pos 1 in
                loop newPos (slide cur 1) 0 newPos $
                  addEscape (ES.CodePoint 0x27 {-'-}) chunk0 pos revChunks

              0x5C {-\-} ->
                case eatEscape (P.plus pos 1) end cur of
                  EscapeUnicode delta code ->
                    let !newPos = P.plus pos delta in
                    loop newPos (slide cur (fromIntegral delta)) 0 newPos $
                      addEscape (ES.CodePoint code) chunk0 pos revChunks

                  EscapeProblem c x ->
                    Err c (E.StringEscape x)

                  EscapeEndOfFile ->
                    Err (slide cur 1) E.StringEndless_Single

              0x0A {-\n-} ->
                Err cur E.StringEndless_Single

              _ ->
                loop (P.plus pos 1) (slide cur 1) 0 chunk0 revChunks

          13 ->
            Err cur E.StringNotUtf8

          state' ->
            loop (P.plus pos 1) cur state' chunk0 revChunks
      else
        Err cur E.StringEndless_Single



-- MULTI STRINGS


multiString :: P.Pos -> P.Pos -> Cursor -> StringResult
multiString start end cursor0 =
    loop start3 (slide cursor0 3) 0 start3 []
  where
    !start3 = P.plus start 3

    loop pos cur state chunk0 revChunks =
      if ltAddr pos end
      then
        let
          !w = P.byteAt pos 0
        in
        case Literals.next string_fsm w state of
          0 ->
            loop (P.plus pos 1) (slide cur 1) 0 chunk0 revChunks

          117 ->
            case w of
              0x22 {-"-} ->
                let !pos2 = P.plus pos 2 in
                if ltAddr pos2 end && isDoubleQuote (P.plus pos 1) end && isDoubleQuote pos2 end
                then
                  Ok (P.plus pos 3) (slide cur 3) $
                    finalize chunk0 pos revChunks
                else
                  let !pos1 = P.plus pos 1 in
                  loop pos1 (slide cur 1) 0 pos1 $
                    addEscape (ES.CodePoint 0x22 {-"-}) chunk0 pos revChunks

              0x27 {-'-} ->
                let !pos1 = P.plus pos 1 in
                loop pos1 (slide cur 1) 0 pos1 $
                  addEscape (ES.CodePoint 0x27 {-'-}) chunk0 pos revChunks

              0x0A {-\n-} ->
                let !pos1 = P.plus pos 1 in
                loop pos1 (newline cur) 0 pos1 $
                  addEscape (ES.CodePoint 0x0A {-\n-}) chunk0 pos revChunks

              0x0D {-\r-} ->
                let !pos1 = P.plus pos 1 in
                loop pos1 cur 0 pos1 $
                  addEscape (ES.CodePoint 0x0D {-\r-}) chunk0 pos revChunks

              0x5C {-\-} ->
                case eatEscape (P.plus pos 1) end cur of
                  EscapeUnicode delta code ->
                    let !newPos = P.plus pos delta in
                    loop newPos (slide cur (fromIntegral delta)) 0 newPos $
                      addEscape (ES.CodePoint code) chunk0 pos revChunks

                  EscapeProblem c x ->
                    Err c (E.StringEscape x)

                  EscapeEndOfFile ->
                    Err cursor0 E.StringEndless_Multi

              _ ->
                loop (P.plus pos 1) (slide cur 1) 0 chunk0 revChunks

          13 ->
            Err cur E.StringNotUtf8

          state' ->
            loop (P.plus pos 1) cur state' chunk0 revChunks
      else
        Err cursor0 E.StringEndless_Multi



-- ESCAPE CHARACTERS


type Escape :: UnliftedType
data Escape
  = EscapeUnicode {-# UNPACK #-} !Int {-# UNPACK #-} !Int
  | EscapeEndOfFile
  | EscapeProblem Cursor E.Escape


eatEscape :: P.Pos -> P.Pos -> Cursor -> Escape
eatEscape pos end cur =
  if notLtAddr pos end
  then EscapeEndOfFile
  else
    case P.byteAt pos 0 of
      0x6E {-n-} -> EscapeUnicode 2 0x0A {-n-}
      0x72 {-r-} -> EscapeUnicode 2 0x0D {-r-}
      0x74 {-t-} -> EscapeUnicode 2 0x09 {-t-}
      0x22 {-"-} -> EscapeUnicode 2 0x22 {-"-}
      0x27 {-'-} -> EscapeUnicode 2 0x27 {-'-}
      0x5C {-\-} -> EscapeUnicode 2 0x5C {-\-}
      0x75 {-u-} -> eatUnicode (P.plus pos 1) end cur
      _                -> EscapeProblem cur E.EscapeUnknown


eatUnicode :: P.Pos -> P.Pos -> Cursor -> Escape
eatUnicode pos end cur =
  if notLtAddr pos end || neIndex pos 0 0x7B {- { -}
  then EscapeProblem cur (E.BadUnicodeFormat 2)
  else
    let
      !digitPos = P.plus pos 1
      !(# newPos, code #) = Number.chompHex digitPos end
      !numDigits = P.minus newPos digitPos
    in
    if notLtAddr newPos end || neIndex newPos 0 0x7D {- } -} then
      EscapeProblem cur $ E.BadUnicodeFormat (fromIntegral (2 + P.minus newPos pos))

    else if code < 0 || 0x10FFFF < code then
      EscapeProblem cur $ E.BadUnicodeCode (fromIntegral (3 + P.minus newPos pos))

    else if Flags.firmianaChecks () && 0xD800 <= code && code <= 0xDFFF then
      EscapeProblem cur $ E.BadUnicodeSurrogate (fromIntegral (3 + P.minus newPos pos))

    else if numDigits < 4 || 6 < numDigits then
      EscapeProblem cur $
        E.BadUnicodeLength (fromIntegral (3 + P.minus newPos pos)) numDigits code

    else
      let !codePoint = fromIntegral code in
      EscapeUnicode (numDigits + 4) codePoint



-- STRING FSM
--
-- This table is adapted from Bjoern's UTF-8 FSM in C. Notice state 'c' is
-- added for characters that need special attention in somewhat rare cases.
--
-- Copyright (c) 2008-2010 Bjoern Hoehrmann <bjoern@hoehrmann.de>
-- Available under an MIT license, with a great explanation of the code at:
--   http://bjoern.hoehrmann.de/utf-8/decoder/dfa/


string_fsm :: Literals.FSM
string_fsm =
  [Literals.fsm|
    0 0 0 0 0 0 0 0 0 0 c 0 0 c 0 0
    0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0
    0 0 c 0 0 0 0 c 0 0 0 0 0 0 0 0
    0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0
    0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0
    0 0 0 0 0 0 0 0 0 0 0 0 c 0 0 0
    0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0
    0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0
    1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1
    9 9 9 9 9 9 9 9 9 9 9 9 9 9 9 9
    7 7 7 7 7 7 7 7 7 7 7 7 7 7 7 7
    7 7 7 7 7 7 7 7 7 7 7 7 7 7 7 7
    8 8 2 2 2 2 2 2 2 2 2 2 2 2 2 2
    2 2 2 2 2 2 2 2 2 2 2 2 2 2 2 2
    a 3 3 3 3 3 3 3 3 3 3 3 3 4 3 3
    b 6 6 6 5 8 8 8 8 8 8 8 8 8 8 8
    -------------------------------
    0 1 2 3 5 8 7 1 1 1 4 6 9
    1 1 1 1 1 1 1 1 1 1 1 1 1
    1 0 1 1 1 1 1 0 1 0 1 1 1
    1 2 1 1 1 1 1 2 1 2 1 1 1
    1 1 1 1 1 1 1 2 1 1 1 1 1
    1 2 1 1 1 1 1 1 1 2 1 1 1
    1 1 1 1 1 1 1 3 1 3 1 1 1
    1 3 1 1 1 1 1 3 1 3 1 1 1
    1 3 1 1 1 1 1 1 1 1 1 1 1
  |]



-- CHARACTER HELPERS
--
-- The position returned will be the same as the starting P.Pos if the char is not
-- properly encoded.


char2 :: P.Pos -> P.Pos -> Word8 -> (# P.Pos, Int #)
char2 pos end word =
  if leAddr pos2 end
  then
    let
      !w1 = word
      !w2 = P.byteAt pos 1

      !c1 = unsafeShiftL (fromIntegral (w1 .&. 0x3F)) 6 :: Int
      !c2 = fromIntegral (w2 .&. 0x3F)
    in
    if 0 == Literals.next string_fsm w2 (Literals.next string_fsm w1 0)
    then (# pos2, c1 .|. c2 #)
    else (# pos, placeholder #)
  else
    (# pos, placeholder #)
  where
    !pos2 = P.plus pos 2


char3 :: P.Pos -> P.Pos -> Word8 -> (# P.Pos, Int #)
char3 pos end word =
  if leAddr pos3 end
  then
    let
      !w1 = word
      !w2 = P.byteAt pos 1
      !w3 = P.byteAt pos 2

      !c1 = unsafeShiftL (fromIntegral (w1 .&. 0x0F)) 12 :: Int
      !c2 = unsafeShiftL (fromIntegral (w2 .&. 0x3F)) 6 :: Int
      !c3 = fromIntegral (w3 .&. 0x3F)
    in
    if 0 == Literals.next string_fsm w3 (Literals.next string_fsm w2 (Literals.next string_fsm w1 0))
    then (# pos3, c1 .|. (c2 .|. c3) #)
    else (# pos, placeholder #)
  else
    (# pos, placeholder #)
  where
    !pos3 = P.plus pos 3


char4 :: P.Pos -> P.Pos -> Word8 -> (# P.Pos, Int #)
char4 pos end word =
  if leAddr pos4 end
  then
    let
      !w1 = word
      !w2 = P.byteAt pos 1
      !w3 = P.byteAt pos 2
      !w4 = P.byteAt pos 3

      !c1 = unsafeShiftL (fromIntegral (w1 .&. 0x07)) 18 :: Int
      !c2 = unsafeShiftL (fromIntegral (w2 .&. 0x3F)) 12 :: Int
      !c3 = unsafeShiftL (fromIntegral (w3 .&. 0x3F)) 6 :: Int
      !c4 = fromIntegral (w4 .&. 0x3F)
    in
    if 0 == Literals.next string_fsm w4 (Literals.next string_fsm w3 (Literals.next string_fsm w2 (Literals.next string_fsm w1 0)))
    then (# pos4, (c1 .|. c2) .|. (c3 .|. c4) #)
    else (# pos, placeholder #)
  else
    (# pos, placeholder #)
  where
    !pos4 = P.plus pos 4
