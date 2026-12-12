{-# LANGUAGE BangPatterns, PatternGuards, UnboxedTuples, UnliftedDatatypes #-}
module Parse.Number
  ( Number(..)
  , number
  , Outcome(..)
  , chompInt
  , chompHex
  )
  where


import GHC.Base (UnliftedType)

import GHC.Word (Word8)
import qualified Bytes.Chomp as Var
import qualified Parse.ElmStrict as ElmStrict
import qualified Parse.NumberUnderscore as NU
import qualified Parse.RangeSugar as RangeSugar
import qualified Elm.Float as EF
import Parse.Primitives (Parser, Cursor, ltAddr, notLtAddr, slide)
import qualified Parse.Primitives as P
import qualified Reporting.Error.Syntax as E



-- NUMBERS


data Number
  = Int Integer
  | Float EF.Float


number :: (Cursor -> x) -> (E.Number -> Cursor -> x) -> Parser x Number
number toExpectation toError =
  P.Parser $ \_ (P.State pos end indent cur) ->
    if notLtAddr pos end then
      P.eerr cur toExpectation

    else
      let !w = P.byteAt pos 0 in
      if not (isDecDigit w) then
        P.eerr cur toExpectation

      else
        let
          outcome =
            case w of
              0x30 {-0-} -> chompZero (P.plus pos 1) end
              _                -> chompInt  (P.plus pos 1) end (fromDecDigit w)

          underscoreAt p = ltAddr p end && isUnderscore (P.byteAt p 0)

          -- Ficcus (ITER-a): `1..n` in a `.fic` module: the number ends before the two dots (`p` is at the first one)
          dotsAfter p = ltAddr (P.plus p 1) end && P.byteAt (P.plus p 1) 0 == 0x2E {-.-}
          intBeforeDots n value otherwise_ =
            do  active <- RangeSugar.isActive
                if active
                  then P.cok (Int value) (P.State (P.plus pos n) end indent (slide cur (fromIntegral n)))
                  else otherwise_

          -- Ficus (track E5): the scanner stopped at an underscore: read the literal again with underscores allowed
          underscored =
            case NU.rescan pos (P.minus end pos) of
              NU.OkInt n value ->
                do  let !np = P.plus pos n
                    let !newCur = slide cur (fromIntegral n)
                    P.cok (Int value) (P.State np end indent newCur)

              NU.OkFloat n float ->
                do  let !np = P.plus pos n
                    let !newCur = slide cur (fromIntegral n)
                    P.cok (Float float) (P.State np end indent newCur)

              NU.Err n bad ->
                let
                  problem =
                    do  let !newCur = slide cur (fromIntegral n)
                        P.cerr newCur (toError bad)
                in
                case bad of
                  E.NumberDot value | dotsAfter (P.plus pos n) -> intBeforeDots n value problem
                  _ -> problem

          -- Ficus (track E4): a binary literal, `0b1010`; the scanner above does not know it
          binaryStart =
            w == 0x30
            && ltAddr (P.plus pos 1) end
            && P.byteAt (P.plus pos 1) 0 == 0x62 {-b-}
          -- (fix/elm-strict) in the Elm mode the literal is read as Elm reads it: no binary literal, no underscores
          ficus orElm =
            do  elm <- ElmStrict.isStrict
                if elm then orElm else underscored

          elmOutcome =
            case outcome of
              Err newPos problem
                | underscoreAt newPos -> ficus (errAt newPos problem)
                | E.NumberDot value <- problem, dotsAfter newPos -> intBeforeDots (P.minus newPos pos) value (errAt newPos problem)
                | otherwise -> errAt newPos problem

              OkInt newPos n ->
                do  let !newCur = slide cur (fromIntegral (P.minus newPos pos))
                    let !integer = Int n
                    let !newState = P.State newPos end indent newCur
                    P.cok integer newState

              OkFloat newPos
                | underscoreAt newPos -> ficus (floatAt newPos)
                | otherwise -> floatAt newPos

          errAt newPos problem =
            do  let !newCur = slide cur (fromIntegral (P.minus newPos pos))
                P.cerr newCur (toError problem)

          floatAt newPos =
            do  let !newCur = slide cur (fromIntegral (P.minus newPos pos))
                let !newState = P.State newPos end indent newCur
                float <- EF.fromAddr pos newPos
                P.cok (Float float) newState
        in
        if binaryStart then ficus elmOutcome else elmOutcome



isUnderscore :: Word8 -> Bool
isUnderscore w =
  w == 0x5F



-- CHOMP OUTCOME


-- first Int is newPos
--
type Outcome :: UnliftedType
data Outcome
  = Err P.Pos E.Number
  | OkInt P.Pos Integer
  | OkFloat P.Pos



-- CHOMP INT


chompInt :: P.Pos -> P.Pos -> Integer -> Outcome
chompInt pos end !n =
  if notLtAddr pos end
  then OkInt pos n
  else
    case P.byteAt pos 0 of
      w | isDecDigit w     -> chompInt (P.plus pos 1) end (10 * n + fromDecDigit w)
      0x2E {-.-}     -> chompFraction pos end n
      0x65 {-e-}     -> chompExponent (P.plus pos 1) end
      0x45 {-E-}     -> chompExponent (P.plus pos 1) end
      w | badEnd pos end w -> Err pos E.NumberEnd
      _                    -> OkInt pos n



-- CHOMP FRACTION


chompFraction :: P.Pos -> P.Pos -> Integer -> Outcome
chompFraction pos end n =
  let
    !pos1 = P.plus pos 1
  in
  if ltAddr pos1 end && isDecDigit (P.byteAt pos1 0)
  then chompFractionHelp (P.plus pos1 1) end
  else Err pos (E.NumberDot n)


chompFractionHelp :: P.Pos -> P.Pos -> Outcome
chompFractionHelp pos end =
  if notLtAddr pos end
  then OkFloat pos
  else
    case P.byteAt pos 0 of
      w | isDecDigit w     -> chompFractionHelp (P.plus pos 1) end
      0x65 {-e-}     -> chompExponent (P.plus pos 1) end
      0x45 {-E-}     -> chompExponent (P.plus pos 1) end
      w | badEnd pos end w -> Err pos E.NumberEnd
      _                    -> OkFloat pos



-- CHOMP EXPONENT


chompExponent :: P.Pos -> P.Pos -> Outcome
chompExponent pos end =
  if notLtAddr pos end
  then Err pos E.NumberEnd
  else
    case P.byteAt pos 0 of
      w | isDecDigit w -> chompExponentHelp (P.plus pos 1) end
      0x2B {-+-} -> chompExponentSigned pos end
      0x2D {---} -> chompExponentSigned pos end
      _                -> Err pos E.NumberEnd


chompExponentSigned :: P.Pos -> P.Pos -> Outcome
chompExponentSigned pos end =
  let !pos1 = P.plus pos 1 in
  if ltAddr pos1 end && isDecDigit (P.byteAt pos1 0)
  then chompExponentHelp (P.plus pos 2) end
  else Err pos E.NumberEnd


chompExponentHelp :: P.Pos -> P.Pos -> Outcome
chompExponentHelp pos end =
  if ltAddr pos end && isDecDigit (P.byteAt pos 0)
  then chompExponentHelp (P.plus pos 1) end
  else OkFloat pos



-- CHOMP ZERO


chompZero :: P.Pos -> P.Pos -> Outcome
chompZero pos end =
  if notLtAddr pos end
  then OkInt pos 0
  else
    case P.byteAt pos 0 of
      0x78 {-x-}     -> chompHexInt (P.plus pos 1) end
      0x2E {-.-}     -> chompFraction pos end 0
      w | isDecDigit w     -> Err pos E.NumberNoLeadingZero
        | badEnd pos end w -> Err pos E.NumberEnd
        | otherwise        -> OkInt pos 0


chompHexInt :: P.Pos -> P.Pos -> Outcome
chompHexInt pos end =
  let !(# newPos, answer #) = chompHex pos end in
  if answer < 0
  then Err newPos E.NumberHexDigit
  else OkInt newPos answer



-- CHOMP HEX


-- Return -1 if it has NO digits
-- Return -2 if it has BAD digits

{-# INLINE chompHex #-}
chompHex :: P.Pos -> P.Pos -> (# P.Pos, Integer #)
chompHex pos end =
  chompHexHelp pos end (-1) 0


chompHexHelp :: P.Pos -> P.Pos -> Integer -> Integer -> (# P.Pos, Integer #)
chompHexHelp pos end answer accumulator =
  if notLtAddr pos end then
    (# pos, answer #)
  else
    let
      !newAnswer =
        stepHex pos end (P.byteAt pos 0) accumulator
    in
    if newAnswer < 0 then
      (# pos, if newAnswer == -1 then answer else -2 #)
    else
      chompHexHelp (P.plus pos 1) end newAnswer newAnswer


{-# INLINE stepHex #-}
stepHex :: P.Pos -> P.Pos -> Word8 -> Integer -> Integer
stepHex pos end w acc
  | between 0x30 w 0x39 {-0-9-} = 16 * acc + fromDecDigit w
  | between 0x61 w 0x66 {-a-f-} = 16 * acc + fromLowerHex w
  | between 0x41 w 0x46 {-A-F-} = 16 * acc + fromUpperHex w
  | badEnd pos end w                        = -2
  | True                                    = -1



-- HELPERS


badEnd :: P.Pos -> P.Pos -> Word8 -> Bool
badEnd pos end w =
  ltAddr pos (Var.chompInner pos end w)


{-# INLINE isDecDigit #-}
isDecDigit :: Word8 -> Bool
isDecDigit word =
  between 0x30 word 0x39 {-0-} {-9-}


{-# INLINE between #-}
between :: Word8 -> Word8 -> Word8 -> Bool
between lo word hi =
  word <= hi
  &&
  word >= lo


{-# INLINE fromDecDigit #-}
{-# INLINE fromUpperHex #-}
{-# INLINE fromLowerHex #-}

fromDecDigit :: Word8 -> Integer
fromUpperHex :: Word8 -> Integer
fromLowerHex :: Word8 -> Integer

fromDecDigit w = fromIntegral (     w - 0x30 {-0-})
fromUpperHex w = fromIntegral (10 + w - 0x41 {-A-})
fromLowerHex w = fromIntegral (10 + w - 0x61 {-a-})
