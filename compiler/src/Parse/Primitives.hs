{-# LANGUAGE BangPatterns, ExtendedLiterals, MagicHash, UnboxedTuples,
UnliftedDatatypes, UnliftedNewtypes
#-}
module Parse.Primitives
  ( fromByteString
  , Parser(..)
  , PStep(..)
  , cok, eok, cerr, eerr
  , State(..)
  , Modes
  , hasMode, setModes, isMode
  , Indent
  , indentWord
  , Anchor
  , touch
  , sliceBytes
  --
  , Pos
  , plus
  , minus
  , byteAt
  --
  , Cursor
  , slide
  , back
  , newline
  , toWord64
  , fromWord64
  , toCol
  , isLineStart
  , isAligned
  , isIndented
  , distanceToIndent
  --
  , oneOf, oneOfWithFallback
  , inContext, specialize
  , getPosition, getRegion, addLocation, addEnd
  , withIndent, withBacksetIndent
  , word1, word2
  , Snippet(..)
  , fromSnippet
  --
  , eqAddr, ltAddr, leAddr, notLtAddr, ltAddrOff
  , eqIndex, neIndex
  --
  , skipUtf8
  --
  , k2, k3, k4, k5, k6, k7, k8, k9, k10, k11, k12
  )
  where


import qualified Control.Applicative as Applicative (Applicative(..))
import qualified Data.ByteString.Internal as B
import GHC.Base (UnliftedType)
import GHC.Exts (isTrue#, Word(W#))
import GHC.ForeignPtr (ForeignPtr(..), ForeignPtrContents)
import GHC.Int (Int(..))
import GHC.Prim
import GHC.Word (Word8(W8#), Word32(..))

import qualified Bytes
import Bytes.Chomp (chompInner)
import Bytes.Cursor
import qualified Literals

import qualified Reporting.Annotation as A



-- PARSER


-- T5-A1: a first order step type (rank 1, so it can be translated to Firmiana).
-- The parser stays in IO: names and strings are copied out of the buffer.


newtype Parser x a =
  Parser (ForeignPtrContents -> State -> IO (PStep x a))


data PStep x a
  = Cok a State                  -- consumed ok
  | Eok a State                  -- empty ok
  | Cerr Cursor (Cursor -> x)    -- consumed err
  | Eerr Cursor (Cursor -> x)    -- empty err


{-# INLINE cok #-}
cok :: a -> State -> IO (PStep x a)
cok a s =
  return (Cok a s)


{-# INLINE eok #-}
eok :: a -> State -> IO (PStep x a)
eok a s =
  return (Eok a s)


{-# INLINE cerr #-}
cerr :: Cursor -> (Cursor -> x) -> IO (PStep x a)
cerr cur toError =
  return (Cerr cur toError)


{-# INLINE eerr #-}
eerr :: Cursor -> (Cursor -> x) -> IO (PStep x a)
eerr cur toError =
  return (Eerr cur toError)


type State :: UnliftedType
data State =
  State
    { _pos :: Pos
    , _end :: Pos
    , _indent :: Indent
    , _cursor :: Cursor
    , _modes :: Modes
    }


-- T5-A7: the modes of one parse as bits (Parse.ElmStrict, Parse.RangeSugar), 0 at its start. A field of the state: no global
-- cell and no thread numbers.
newtype Modes = Modes Word#


{-# INLINE hasMode #-}
hasMode :: Word -> Modes -> Bool
hasMode (W# bit) (Modes modes) =
  isTrue# (neWord# (and# modes bit) 0##)


-- | set the bits of a mode, consuming nothing
{-# INLINE setModes #-}
setModes :: Word -> Parser x ()
setModes (W# bits) =
  Parser $ \_ (State pos end indent cur (Modes modes)) ->
    eok () (State pos end indent cur (Modes (or# modes bits)))


-- | is a bit of this mode set? (consuming nothing)
{-# INLINE isMode #-}
isMode :: Word -> Parser x Bool
isMode bit =
  Parser $ \_ state@(State _ _ _ _ modes) ->
    eok (hasMode bit modes) state


newtype Indent = Indent Word32#


{-# INLINE indentWord #-}
indentWord :: Indent -> Word32
indentWord (Indent indent) =
  W32# indent


-- what keeps the buffer of the positions alive
type Anchor = ForeignPtrContents


-- | the value, the buffer of the anchor being alive until here
{-# INLINE touch #-}
touch :: Anchor -> a -> IO a
touch =
  Bytes.touch


{-# INLINE sliceBytes #-}
sliceBytes :: Anchor -> Pos -> Pos -> B.ByteString
sliceBytes fpc pos@(Pos addr) end =
  B.BS (ForeignPtr addr fpc) (minus end pos)



-- CURSOR
--
-- Bytes.Cursor has the type; what needs an indent is here.


{-# INLINE isLineStart #-}
isLineStart :: Cursor -> Bool
isLineStart (Cursor cur) =
  isTrue# (eqWord# 0## (narrow32Word# (word64ToWord# cur)))


{-# INLINE isAligned #-}
isAligned :: Indent -> Cursor -> Bool
isAligned (Indent indent) (Cursor cur) =
  isTrue# (eqWord32# (wordToWord32# (word64ToWord# cur)) indent)


{-# INLINE isIndented #-}
isIndented :: Indent -> Cursor -> Bool
isIndented (Indent indent) (Cursor cur) =
  isTrue# (gtWord32# (wordToWord32# (word64ToWord# cur)) indent)


distanceToIndent :: Indent -> Cursor -> Word32
distanceToIndent (Indent indent) (Cursor cur) =
  W32# (subWord32# indent (wordToWord32# (word64ToWord# cur)))



-- FUNCTOR


instance Functor (Parser x) where
  {-# INLINE fmap #-}
  fmap f (Parser parser) =
    Parser $ \fpc state ->
      do  result <- parser fpc state
          case result of
            Cok a s -> cok (f a) s
            Eok a s -> eok (f a) s
            Cerr c t -> cerr c t
            Eerr c t -> eerr c t



-- APPLICATIVE


instance Applicative.Applicative (Parser x) where
  {-# INLINE pure #-}
  pure value =
    Parser $ \_ state ->
      eok value state

  {-# INLINE (<*>) #-}
  (<*>) (Parser parserFunc) (Parser parserArg) =
    Parser $ \fpc state ->
      do  result <- parserFunc fpc state
          case result of
            Cok func s1 ->
              do  result2 <- parserArg fpc s1
                  case result2 of
                    Cok arg s2 -> cok (func arg) s2
                    Eok arg s2 -> cok (func arg) s2
                    Cerr c t -> cerr c t
                    Eerr c t -> cerr c t

            Eok func s1 ->
              do  result2 <- parserArg fpc s1
                  case result2 of
                    Cok arg s2 -> cok (func arg) s2
                    Eok arg s2 -> eok (func arg) s2
                    Cerr c t -> cerr c t
                    Eerr c t -> eerr c t

            Cerr c t -> cerr c t
            Eerr c t -> eerr c t



-- ONE OF


{-# INLINE oneOf #-}
oneOf :: (Cursor -> x) -> [Parser x a] -> Parser x a
oneOf toError parsers =
  Parser $ \fpc state ->
    oneOfHelp fpc state toError parsers


oneOfHelp :: ForeignPtrContents -> State -> (Cursor -> x) -> [Parser x a] -> IO (PStep x a)
oneOfHelp fpc state toError parsers =
  case parsers of
    Parser parser : parsers' ->
      do  result <- parser fpc state
          case result of
            Eerr _ _ -> oneOfHelp fpc state toError parsers'
            _ -> return result

    [] ->
      let
        !(State _ _ _ cur _) = state
      in
      eerr cur toError



-- ONE OF WITH FALLBACK


{-# INLINE oneOfWithFallback #-}
oneOfWithFallback :: [Parser x a] -> a -> Parser x a -- PERF is this function okay? Worried about allocation/laziness with fallback values.
oneOfWithFallback parsers fallback =
  Parser $ \fpc state ->
    oowfHelp fpc state parsers fallback


oowfHelp :: ForeignPtrContents -> State -> [Parser x a] -> a -> IO (PStep x a)
oowfHelp fpc state parsers fallback =
  case parsers of
    [] ->
      eok fallback state

    Parser parser : parsers' ->
      do  result <- parser fpc state
          case result of
            Eerr _ _ -> oowfHelp fpc state parsers' fallback
            _ -> return result



-- MONAD


instance Monad (Parser x) where
  {-# INLINE (>>=) #-}
  (Parser parserA) >>= callback =
    Parser $ \fpc state ->
      do  result <- parserA fpc state
          case result of
            Cok a s ->
              case callback a of
                Parser parserB ->
                  do  result2 <- parserB fpc s
                      case result2 of
                        Eok b s2 -> cok b s2
                        Eerr c t -> cerr c t
                        _ -> return result2

            Eok a s ->
              case callback a of
                Parser parserB -> parserB fpc s

            Cerr c t -> cerr c t
            Eerr c t -> eerr c t



-- FROM BYTESTRING


fromByteString :: Parser x a -> (Cursor -> x) -> B.ByteString -> IO (Either x a)
fromByteString (Parser parser) toBadEnd (B.BS (ForeignPtr pos fpc) (I# len)) =
  do  !result <- finish toBadEnd =<< parser fpc state
      Bytes.touch fpc result
  where
    state = State (Pos pos) (Pos (plusAddr# pos len)) (Indent 0#Word32) (Cursor 0#Word64) (Modes 0##)


{-# INLINE finish #-}
finish :: (Cursor -> x) -> PStep x a -> IO (Either x a)
finish toBadEnd result =
  case result of
    Cok a s -> toOk toBadEnd a s
    Eok a s -> toOk toBadEnd a s
    Cerr c t -> toErr c t
    Eerr c t -> toErr c t


toOk :: (Cursor -> x) -> a -> State -> IO (Either x a)
toOk toBadEnd !a (State pos end _ cur _) =
  if eqAddr pos end
  then return (Right a)
  else return (Left (toBadEnd cur))


toErr :: Cursor -> (Cursor -> x) -> IO (Either x a)
toErr cur toError =
  return (Left (toError cur))



-- FROM SNIPPET


data Snippet =
  Snippet
    { _s_fpc :: ForeignPtrContents
    , _s_pos :: Pos
    , _s_end :: Pos
    , _s_cur :: Cursor
    }


fromSnippet :: Parser x a -> (Cursor -> x) -> Snippet -> IO (Either x a)
fromSnippet (Parser parser) toBadEnd (Snippet fpc pos end cur) =
  do  !result <- finish toBadEnd =<< parser fpc state
      Bytes.touch fpc result
  where
    state = State pos end (Indent 0#Word32) cur (Modes 0##)



-- POSITION


{-# INLINE getPosition #-}
getPosition :: Parser x A.Position
getPosition =
  Parser $ \_ state@(State _ _ _ cur _) ->
    eok (A.Position cur) state


getRegion :: Parser x () -> Parser x A.Region
getRegion (Parser parser) =
  Parser $ \fpc state@(State _ _ _ start _) ->
    do  result <- parser fpc state
        case result of
          Cok () s@(State _ _ _ end _) -> cok (A.Region start end) s
          Eok () s@(State _ _ _ end _) -> eok (A.Region start end) s
          Cerr c t -> cerr c t
          Eerr c t -> eerr c t


addLocation :: Parser x a -> Parser x (A.Located a)
addLocation (Parser parser) =
  Parser $ \fpc state@(State _ _ _ start _) ->
    do  result <- parser fpc state
        case result of
          Cok a s@(State _ _ _ end _) -> cok (A.At (A.Region start end) a) s
          Eok a s@(State _ _ _ end _) -> eok (A.At (A.Region start end) a) s
          Cerr c t -> cerr c t
          Eerr c t -> eerr c t


addEnd :: A.Position -> a -> Parser x (A.Located a)
addEnd start value =
  Parser $ \_ state@(State _ _ _ cur _) ->
    eok (A.at start (A.Position cur) value) state



-- INDENT


withIndent :: Parser x a -> Parser x a
withIndent (Parser parser) =
  Parser $ \fpc (State pos end oldIndent cur modes) ->
    do  result <- parser fpc (State pos end (toIndent cur) cur modes)
        restoreIndent oldIndent result


withBacksetIndent :: Word32 -> Parser x a -> Parser x a
withBacksetIndent backset (Parser parser) =
  Parser $ \fpc (State pos end oldIndent cur modes) ->
    do  result <- parser fpc (State pos end (backsetIndent (toIndent cur) backset) cur modes)
        restoreIndent oldIndent result


{-# INLINE restoreIndent #-}
restoreIndent :: Indent -> PStep x a -> IO (PStep x a)
restoreIndent indent result =
  case result of
    Cok a (State p e _ c m) -> cok a (State p e indent c m)
    Eok a (State p e _ c m) -> eok a (State p e indent c m)
    _ -> return result


toIndent :: Cursor -> Indent
toIndent (Cursor cur) =
  Indent (wordToWord32# (word64ToWord# cur))


{-# INLINE backsetIndent #-}
backsetIndent :: Indent -> Word32 -> Indent
backsetIndent (Indent indent) (W32# backset) =
  Indent (subWord32# indent backset)



-- CONTEXT


inContext :: (x -> Cursor -> y) -> Parser y start -> Parser x a -> Parser y a
inContext addContext (Parser parserStart) (Parser parserA) =
  Parser $ \fpc state@(State _ _ _ cur _) ->
    do  resultS <- parserStart fpc state
        case resultS of
          Cok _ s ->
            do  result <- parserA fpc s
                case result of
                  Cok a s2 -> cok a s2
                  Eok a s2 -> cok a s2
                  Cerr c tx -> cerr cur (addContext (tx c))
                  Eerr c tx -> cerr cur (addContext (tx c))

          Eok _ s ->
            do  result <- parserA fpc s
                case result of
                  Cok a s2 -> cok a s2
                  Eok a s2 -> eok a s2
                  Cerr c tx -> cerr cur (addContext (tx c))
                  Eerr c tx -> eerr cur (addContext (tx c))

          Cerr c t -> cerr c t
          Eerr c t -> eerr c t


specialize :: (x -> Cursor -> y) -> Parser x a -> Parser y a
specialize addContext (Parser parser) =
  Parser $ \fpc state@(State _ _ _ cur _) ->
    do  result <- parser fpc state
        case result of
          Cok a s -> cok a s
          Eok a s -> eok a s
          Cerr c tx -> cerr cur (addContext (tx c))
          Eerr c tx -> eerr cur (addContext (tx c))



-- SYMBOLS


{-# INLINE word1 #-}
word1 :: Word8 -> (Cursor -> x) -> Parser x ()
word1 (W8# word) toError =
  word1# word toError


word1# :: Word8# -> (Cursor -> x) -> Parser x ()
word1# word toError =
  Parser $ \_ (State pos end indent cur modes) ->
    if ltAddr pos end && eqIndex pos 0 (W8# word) then
      let !newState = State (plus pos 1) end indent (slide cur 1) modes in
      cok () newState
    else
      eerr cur toError


{-# INLINE word2 #-}
word2 :: Word8 -> Word8 -> (Cursor -> x) -> Parser x ()
word2 (W8# w1) (W8# w2) toError =
  word2# w1 w2 toError


word2# :: Word8# -> Word8# -> (Cursor -> x) -> Parser x ()
word2# w1 w2 toError =
  Parser $ \_ (State pos end indent cur modes) ->
    if ltAddrOff pos 1 end && eqIndex pos 0 (W8# w1) && eqIndex pos 1 (W8# w2) then
      let !newState = State (plus pos 2) end indent (slide cur 2) modes in
      cok () newState
    else
      eerr cur toError



-- SKIP UTF8


{-# INLINE skipUtf8 #-}
skipUtf8 :: Pos -> Pos -> Word8 -> Pos
skipUtf8 (Pos pos) (Pos end) (W8# w) =
  Pos (skipUtf8# pos end w)


skipUtf8# :: Addr# -> Addr# -> Word8# -> Addr#
skipUtf8# pos end w
  | isTrue# (eqWord8# w 0x00#Word8) = pos
  | isTrue# (ltWord8# w 0x80#Word8) = plusAddr# pos 1#
  | isTrue# (ltWord8# w 0xE0#Word8) = let !pos2 = plusAddr# pos 2# in if leAddr (Pos pos2) (Pos end) && isTrue# (eqWord8# 0#Word8                                       (stepOff t# pos 1# (step t# w 0#Word8)))   then pos2 else pos
  | isTrue# (ltWord8# w 0xF0#Word8) = let !pos3 = plusAddr# pos 3# in if leAddr (Pos pos3) (Pos end) && isTrue# (eqWord8# 0#Word8                    (stepOff t# pos 2# (stepOff t# pos 1# (step t# w 0#Word8))))  then pos3 else pos
  | otherwise                       = let !pos4 = plusAddr# pos 4# in if leAddr (Pos pos4) (Pos end) && isTrue# (eqWord8# 0#Word8 (stepOff t# pos 3# (stepOff t# pos 2# (stepOff t# pos 1# (step t# w 0#Word8))))) then pos4 else pos
  where
    !(Literals.FSM t#) = Bytes.utf8_fsm


step :: Addr# -> Word8# -> Word8# -> Word8#
step table w state =
  indexWord8OffAddr# table (256# +# word2Int# (word8ToWord# state) +# int8ToInt# (indexInt8OffAddr# table (word2Int# (word8ToWord# w))))


stepOff :: Addr# -> Addr# -> Int# -> Word8# -> Word8#
stepOff table pos off state =
  step table (indexWord8OffAddr# pos off) state



-- KEYWORDS
--
-- The parsers of Parse.Keyword_TH.
--
-- PERF consider reading Word16/Word32/Word64 to go a bit faster.


{-# INLINE k2 #-}
k2 :: Word8 -> Word8 -> (Cursor -> x) -> Parser x ()
k2 w1 w2 toError =
  Parser $ \_ (State pos end indent cur modes) ->
    let !pos2 = plus pos 2 in
    if leAddr pos2 end
      && eqIndex pos 0 w1
      && eqIndex pos 1 w2
      && isNotDirtyEnd pos2 end
    then
      let !s = State pos2 end indent (slide cur 2) modes in cok () s
    else
      eerr cur toError


{-# INLINE k3 #-}
k3 :: Word8 -> Word8 -> Word8 -> (Cursor -> x) -> Parser x ()
k3 w1 w2 w3 toError =
  Parser $ \_ (State pos end indent cur modes) ->
    let !pos3 = plus pos 3 in
    if leAddr pos3 end
      && eqIndex pos 0 w1
      && eqIndex pos 1 w2
      && eqIndex pos 2 w3
      && isNotDirtyEnd pos3 end
    then
      let !s = State pos3 end indent (slide cur 3) modes in cok () s
    else
      eerr cur toError


{-# INLINE k4 #-}
k4 :: Word8 -> Word8 -> Word8 -> Word8 -> (Cursor -> x) -> Parser x ()
k4 w1 w2 w3 w4 toError =
  Parser $ \_ (State pos end indent cur modes) ->
    let !pos4 = plus pos 4 in
    if leAddr pos4 end
      && eqIndex pos 0 w1
      && eqIndex pos 1 w2
      && eqIndex pos 2 w3
      && eqIndex pos 3 w4
      && isNotDirtyEnd pos4 end
    then
      let !s = State pos4 end indent (slide cur 4) modes in cok () s
    else
      eerr cur toError


{-# INLINE k5 #-}
k5 :: Word8 -> Word8 -> Word8 -> Word8 -> Word8 -> (Cursor -> x) -> Parser x ()
k5 w1 w2 w3 w4 w5 toError =
  Parser $ \_ (State pos end indent cur modes) ->
    let !pos5 = plus pos 5 in
    if leAddr pos5 end
      && eqIndex pos 0 w1
      && eqIndex pos 1 w2
      && eqIndex pos 2 w3
      && eqIndex pos 3 w4
      && eqIndex pos 4 w5
      && isNotDirtyEnd pos5 end
    then
      let !s = State pos5 end indent (slide cur 5) modes in cok () s
    else
      eerr cur toError


{-# INLINE k6 #-}
k6 :: Word8 -> Word8 -> Word8 -> Word8 -> Word8 -> Word8 -> (Cursor -> x) -> Parser x ()
k6 w1 w2 w3 w4 w5 w6 toError =
  Parser $ \_ (State pos end indent cur modes) ->
    let !pos6 = plus pos 6 in
    if leAddr pos6 end
      && eqIndex pos 0 w1
      && eqIndex pos 1 w2
      && eqIndex pos 2 w3
      && eqIndex pos 3 w4
      && eqIndex pos 4 w5
      && eqIndex pos 5 w6
      && isNotDirtyEnd pos6 end
    then
      let !s = State pos6 end indent (slide cur 6) modes in cok () s
    else
      eerr cur toError


{-# INLINE k7 #-}
k7 :: Word8 -> Word8 -> Word8 -> Word8 -> Word8 -> Word8 -> Word8 -> (Cursor -> x) -> Parser x ()
k7 w1 w2 w3 w4 w5 w6 w7 toError =
  Parser $ \_ (State pos end indent cur modes) ->
    let !pos7 = plus pos 7 in
    if leAddr pos7 end
      && eqIndex pos 0 w1
      && eqIndex pos 1 w2
      && eqIndex pos 2 w3
      && eqIndex pos 3 w4
      && eqIndex pos 4 w5
      && eqIndex pos 5 w6
      && eqIndex pos 6 w7
      && isNotDirtyEnd pos7 end
    then
      let !s = State pos7 end indent (slide cur 7) modes in cok () s
    else
      eerr cur toError


{-# INLINE k8 #-}
k8 :: Word8 -> Word8 -> Word8 -> Word8 -> Word8 -> Word8 -> Word8 -> Word8 -> (Cursor -> x) -> Parser x ()
k8 w1 w2 w3 w4 w5 w6 w7 w8 toError =
  Parser $ \_ (State pos end indent cur modes) ->
    let !pos8 = plus pos 8 in
    if leAddr pos8 end
      && eqIndex pos 0 w1
      && eqIndex pos 1 w2
      && eqIndex pos 2 w3
      && eqIndex pos 3 w4
      && eqIndex pos 4 w5
      && eqIndex pos 5 w6
      && eqIndex pos 6 w7
      && eqIndex pos 7 w8
      && isNotDirtyEnd pos8 end
    then
      let !s = State pos8 end indent (slide cur 8) modes in cok () s
    else
      eerr cur toError


{-# INLINE k9 #-}
k9 :: Word8 -> Word8 -> Word8 -> Word8 -> Word8 -> Word8 -> Word8 -> Word8 -> Word8 -> (Cursor -> x) -> Parser x ()
k9 w1 w2 w3 w4 w5 w6 w7 w8 w9 toError =
  Parser $ \_ (State pos end indent cur modes) ->
    let !pos9 = plus pos 9 in
    if leAddr pos9 end
      && eqIndex pos 0 w1
      && eqIndex pos 1 w2
      && eqIndex pos 2 w3
      && eqIndex pos 3 w4
      && eqIndex pos 4 w5
      && eqIndex pos 5 w6
      && eqIndex pos 6 w7
      && eqIndex pos 7 w8
      && eqIndex pos 8 w9
      && isNotDirtyEnd pos9 end
    then
      let !s = State pos9 end indent (slide cur 9) modes in cok () s
    else
      eerr cur toError


{-# INLINE k10 #-}
k10 :: Word8 -> Word8 -> Word8 -> Word8 -> Word8 -> Word8 -> Word8 -> Word8 -> Word8 -> Word8 -> (Cursor -> x) -> Parser x ()
k10 w1 w2 w3 w4 w5 w6 w7 w8 w9 w10 toError =
  Parser $ \_ (State pos end indent cur modes) ->
    let !pos10 = plus pos 10 in
    if leAddr pos10 end
      && eqIndex pos 0 w1
      && eqIndex pos 1 w2
      && eqIndex pos 2 w3
      && eqIndex pos 3 w4
      && eqIndex pos 4 w5
      && eqIndex pos 5 w6
      && eqIndex pos 6 w7
      && eqIndex pos 7 w8
      && eqIndex pos 8 w9
      && eqIndex pos 9 w10
      && isNotDirtyEnd pos10 end
    then
      let !s = State pos10 end indent (slide cur 10) modes in cok () s
    else
      eerr cur toError


{-# INLINE k11 #-}
k11 :: Word8 -> Word8 -> Word8 -> Word8 -> Word8 -> Word8 -> Word8 -> Word8 -> Word8 -> Word8 -> Word8 -> (Cursor -> x) -> Parser x ()
k11 w1 w2 w3 w4 w5 w6 w7 w8 w9 w10 w11 toError =
  Parser $ \_ (State pos end indent cur modes) ->
    let !pos11 = plus pos 11 in
    if leAddr pos11 end
      && eqIndex pos  0 w1
      && eqIndex pos  1 w2
      && eqIndex pos  2 w3
      && eqIndex pos  3 w4
      && eqIndex pos  4 w5
      && eqIndex pos  5 w6
      && eqIndex pos  6 w7
      && eqIndex pos  7 w8
      && eqIndex pos  8 w9
      && eqIndex pos  9 w10
      && eqIndex pos 10 w11
      && isNotDirtyEnd pos11 end
    then
      let !s = State pos11 end indent (slide cur 11) modes in cok () s
    else
      eerr cur toError


{-# INLINE k12 #-}
k12 :: Word8 -> Word8 -> Word8 -> Word8 -> Word8 -> Word8 -> Word8 -> Word8 -> Word8 -> Word8 -> Word8 -> Word8 -> (Cursor -> x) -> Parser x ()
k12 w1 w2 w3 w4 w5 w6 w7 w8 w9 w10 w11 w12 toError =
  Parser $ \_ (State pos end indent cur modes) ->
    let !pos12 = plus pos 12 in
    if leAddr pos12 end
      && eqIndex pos  0 w1
      && eqIndex pos  1 w2
      && eqIndex pos  2 w3
      && eqIndex pos  3 w4
      && eqIndex pos  4 w5
      && eqIndex pos  5 w6
      && eqIndex pos  6 w7
      && eqIndex pos  7 w8
      && eqIndex pos  8 w9
      && eqIndex pos  9 w10
      && eqIndex pos 10 w11
      && eqIndex pos 11 w12
      && isNotDirtyEnd pos12 end
    then
      let !s = State pos12 end indent (slide cur 12) modes in cok () s
    else
      eerr cur toError



isNotDirtyEnd :: Pos -> Pos -> Bool
isNotDirtyEnd pos end =
  eqAddr pos end
  ||
  eqAddr pos (chompInner pos end (byteAt pos 0))
