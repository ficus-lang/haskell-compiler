{-# LANGUAGE BangPatterns, BinaryLiterals #-}
module Parse.Symbol
  ( BadOperator(..)
  , operator
  --
  , binopCharSet
  )
  where


import qualified Data.Char as Char
import qualified Data.IntSet as IntSet
import Data.Bits ((.&.), unsafeShiftL)
import GHC.Word (Word8, Word64)

import qualified AST.Prim.Operator as Op
import Parse.Primitives (Parser, Cursor, ltAddr, eqIndex, slide)
import qualified Parse.Primitives as P



-- OPERATOR


data BadOperator
  = BadDot
  | BadPipe
  | BadArrow
  | BadEquals
  | BadHasType


operator :: (Cursor -> x) -> (BadOperator -> Cursor -> x) -> Parser x Op.Name
operator toExpectation toError =
  P.Parser $ \_ (P.State pos end indent cur modes) ->
    if ltAddr pos end
    then
      let
        !w = P.byteAt pos 0
      in
      if isSymbol w
      then
        let
          !newPos = chompOps (P.plus pos 1) end
        in
        case P.minus newPos pos of
          1 ->
            case w of
              0x2E {-.-} -> P.eerr cur (toError BadDot)
              0x7C {-|-} -> P.cerr cur (toError BadPipe)
              0x3D {-=-} -> P.cerr cur (toError BadEquals)
              0x3A {-:-} -> P.cerr cur (toError BadHasType)
              _ ->
                do  let !newState = P.State newPos end indent (slide cur 1) modes
                    op <- Op.fromAddr pos newPos
                    P.cok op newState

          2
            | w == 0x2D {---} && eqIndex pos 1 0x3E {->-} -> P.cerr cur (toError BadArrow)

          width ->
            do  let !newState = P.State newPos end indent (slide cur (fromIntegral width)) modes
                op <- Op.fromAddr pos newPos
                P.cok op newState
      else
        P.eerr cur toExpectation
    else
      P.eerr cur toExpectation


chompOps :: P.Pos -> P.Pos -> P.Pos
chompOps pos end =
  if ltAddr pos end && isSymbol (P.byteAt pos 0)
  then chompOps (P.plus pos 1) end
  else pos



-- IS SYMBOL
--
-- PERF is it faster to encode as an address and skip the branching?


{-# INLINE isSymbol #-}
isSymbol :: Word8 -> Bool
isSymbol w
  | i <  64   = 0 /= (unsafeShiftL (1 :: Word64) i         .&. 0b1111010000000000111011000110001000000000000000000000000000000000)
  | i < 128   = 0 /= (unsafeShiftL (1 :: Word64) (i - 64)  .&. 0b0001000000000000000000000000000001000000000000000000000000000000)
  | otherwise = False
  where
    !i = fromIntegral w :: Int


{-# NOINLINE binopCharSet #-}
binopCharSet :: IntSet.IntSet
binopCharSet =
  IntSet.fromList (map Char.ord "+-/*=.<>:&|^?%!")



