{-# LANGUAGE BangPatterns, ExtendedLiterals, MagicHash, TemplateHaskell, UnboxedTuples #-}
module String
  ( String(..)
  , empty
  , isEmpty
  , size
  , size#
  , toBuilder
  , toRangeBuilder
  , toEscapedBuilder
  , toByteString
  , toChars
  --
  , addSlice
  --
  , ascii
  , asciiExp
  --
  , fromFinal
  , fromAddr
  , fromChars
  --
  , join
  , split
  , contains
  , startsWith
  , dropBytes
  , byteAt
  , slice
  , findByte
  --
  , prepend3
  , fromBytes
  , varIndexed
  , letterName
  , indexed
  --
  , writeChars
  , getWidths
  --
  , equal
  , compareLexical
  , compareFast
  )
  where


import Prelude hiding (String)
import qualified Data.ByteString as BS
import qualified Data.ByteString.Builder as B
import qualified Data.ByteString.Builder.Internal as B
import qualified Data.ByteString.Internal as BS
import qualified Data.Char as Char
import qualified Data.List as List
import GHC.Exts (Char(C#), Int(I#), isTrue#)
import GHC.ForeignPtr (ForeignPtr(..), ForeignPtrContents(PlainPtr))
import GHC.IO (IO(IO))
import GHC.Prim
import GHC.Ptr (Ptr(Ptr))
import GHC.ST (ST(ST), runST)
import GHC.Word (Word8(W8#))
import Language.Haskell.TH (Q, Exp(AppE, LitE, VarE), Lit(BytesPrimL, IntPrimL))
import Language.Haskell.TH.Quote (QuasiQuoter(..))
import Language.Haskell.TH.Syntax (Bytes(..))

import qualified Bytes
import Bytes.Cursor (Pos(..))



-- BYTES


data String =
  String ByteArray#



-- EMPTY


empty :: String
empty =
  runST (ST (\s0 ->
    case newByteArray# 0#           s0 of { (# s1, mba #) ->
    case unsafeFreezeByteArray# mba s1 of { (# s2, ba  #) -> (# s2, String ba #) }}
  ))


isEmpty :: String -> Bool
isEmpty (String ba) =
  isTrue# (sizeofByteArray# ba ==# 0#)



-- SIZE


{-# INLINE size #-}
size :: String -> Int
size (String ba) =
  I# (sizeofByteArray# ba)


{-# INLINE size# #-}
size# :: String -> Int#
size# (String ba) =
  sizeofByteArray# ba



-- TO BUILDER


{-# INLINE toBuilder #-}
toBuilder :: String -> B.Builder
toBuilder =
  \(String ba) -> B.builder (toBuilderHelp 0# (sizeofByteArray# ba) ba)


{-# INLINE toRangeBuilder #-}
toRangeBuilder :: Int# -> Int# -> ByteArray# -> B.Builder
toRangeBuilder start end ba =
  B.builder (toBuilderHelp start (end -# start) ba)


{-# INLINE toBuilderHelp #-}
toBuilderHelp :: Int# -> Int# -> ByteArray# -> B.BuildStep a -> B.BuildStep a
toBuilderHelp start length0 ba k =
    go start length0
  where
    go i len (B.BufferRange (Ptr pos) (Ptr end)) =
      let
        !space = minusAddr# end pos
      in
      if isTrue# (len <=# space) then
        do  copyToAddr ba i pos len
            let !br = B.BufferRange (Ptr (plusAddr# pos len)) (Ptr end)
            k br
      else
        do  copyToAddr ba i pos space
            return $ B.bufferFull 1 (Ptr end) (go (i +# space) (len -# space))


{-# INLINE copyToAddr #-}
copyToAddr :: ByteArray# -> Int# -> Addr# -> Int# -> IO ()
copyToAddr ba i addr len =
  IO $ \s0 ->
    case copyByteArrayToAddr# ba i addr len s0 of
      s1 -> (# s1, () #)



-- TO ESCAPED BUILDER


toEscapedBuilder :: Word8 -> Word8 -> String -> B.Builder
toEscapedBuilder (W8# before) (W8# after) str =
  toEscapedBuilder# before after str


{-# INLINE toEscapedBuilder# #-}
toEscapedBuilder# :: Word8# -> Word8# -> String -> B.Builder
toEscapedBuilder# before after =
  \name -> B.builder (toEscapedBuilderHelp before after name)


{-# INLINE toEscapedBuilderHelp #-}
toEscapedBuilderHelp :: Word8# -> Word8# -> String -> B.BuildStep a -> B.BuildStep a
toEscapedBuilderHelp before after (String ba) k =
    go 0# (sizeofByteArray# ba)
  where
    go off want (B.BufferRange (Ptr pos) (Ptr end)) =
      let
        !have = minusAddr# end pos
      in
      if isTrue# (want <=# have) then
        do  -- PERF test if writing word-by-word is faster
            copyToAddr ba off pos want
            escape pos (plusAddr# pos want)
            let !newBufferRange = B.BufferRange (Ptr (plusAddr# pos want)) (Ptr end)
            k newBufferRange
      else
        do  copyToAddr ba off pos have
            escape pos (plusAddr# pos have)
            return $ B.bufferFull 1 (Ptr end) (go (off +# have) (want -# have))

    escape pos end =
      if isTrue# (ltAddr# pos end)
      then
        if isTrue# (eqWord8# before (indexWord8OffAddr# pos 0#))
        then
          do  IO $ \s0 -> case writeWord8OffAddr# pos 0# after s0 of { s1 -> (# s1, () #) }
              escape (plusAddr# pos 1#) end
        else
          do  escape (plusAddr# pos 1#) end
      else
        return ()



-- FROM PTR


{-# INLINE fromAddr #-}
fromAddr :: Pos -> Pos -> IO String
fromAddr (Pos pos) (Pos end) =
  IO $ \s0 ->
    let
      !len = minusAddr# end pos
    in
    case newByteArray# len s0                   of { (# s1, mba #) ->
    case copyAddrToByteArray# pos mba 0# len s1 of {    s2         ->
    case unsafeFreezeByteArray# mba s2          of { (# s3, ba  #) -> (# s3, String ba #) }}}



-- ASCII LITERALS
--
-- PERF revisit periodically to see if copyAddrToByteArray# can be skipped
-- because new primitives got added to Template Haskell.


ascii :: QuasiQuoter
ascii =
  QuasiQuoter
    { quoteExp  = asciiExp
    , quotePat  = \_ -> fail "cannot use [ascii| ... |] as a pattern"
    , quoteType = \_ -> fail "cannot use [ascii| ... |] as a type"
    , quoteDec  = \_ -> fail "cannot use [ascii| ... |] as a declaration"
    }


asciiExp :: [Char] -> Q Exp
asciiExp chars =
  do  bytes <- traverse toAsciiByte chars
      let (BS.PS fptr off len) = BS.pack bytes
      pure $
        VarE 'fromFinal
          `AppE` LitE (BytesPrimL (Bytes fptr (fromIntegral off) (fromIntegral len)))
          `AppE` LitE (IntPrimL (fromIntegral len))


toAsciiByte :: Char -> Q Word8
toAsciiByte char =
  let
    !word = Char.ord char
  in
  if word < 128
  then pure $ fromIntegral word
  else
    fail $
      "character " ++ show char ++ " is not ASCII, use utf8 QuasiQuoter instead!"


fromFinal :: Addr# -> Int# -> String
fromFinal addr len =
  runST (ST (\s0 ->
    case newByteArray# len                    s0 of { (# s1, mba #) ->
    case copyAddrToByteArray# addr mba 0# len s1 of {    s2         ->
    case unsafeFreezeByteArray# mba           s2 of { (# s3, ba  #) -> (# s3, String ba #) }}}
  ))



-- FROM CHARS


fromChars :: [Char] -> String
fromChars chars0 =
  runST (ST (\s0 ->
    let
      !(I# len) = getWidths chars0
    in
    case newByteArray# len          s0 of { (# s1, mba #) ->
    case loop mba 0# chars0         s1 of {    s2         ->
    case unsafeFreezeByteArray# mba s2 of { (# s3, ba  #) -> (# s3, String ba #) }}}
  ))
  where
    loop mba i chars s0 =
      case chars of
        [] ->
          s0

        (C# c):cs ->
          let
            !w = int2Word# (ord# c)
          in
          if isTrue# (ltWord# w 0x80##) then
              case writeWord8Array# mba i (wordToWord8# w) s0 of { s1 ->
                  loop mba (i +# 1#) cs s1
              }

          else if isTrue# (ltWord# w 0x800##) then
              case writeWord8Array# mba (i      ) (wordToWord8# (or# 0xC0## (            (uncheckedShiftRL# w 6#)))) s0 of { s1 ->
              case writeWord8Array# mba (i +# 1#) (wordToWord8# (or# 0x80## (and# 0x3F## (                  w   )))) s1 of { s2 ->
                  loop mba (i +# 2#) cs s2
              }}

          else if isTrue# (ltWord# w 0x10000##) then
              case writeWord8Array# mba (i      ) (wordToWord8# (or# 0xE0## (            (uncheckedShiftRL# w 12#)))) s0 of { s1 ->
              case writeWord8Array# mba (i +# 1#) (wordToWord8# (or# 0x80## (and# 0x3F## (uncheckedShiftRL# w  6#)))) s1 of { s2 ->
              case writeWord8Array# mba (i +# 2#) (wordToWord8# (or# 0x80## (and# 0x3F## (                  w    )))) s2 of { s3 ->
                  loop mba (i +# 3#) cs s3
              }}}

          else
              case writeWord8Array# mba (i      ) (wordToWord8# (or# 0xF0## (            (uncheckedShiftRL# w 18#)))) s0 of { s1 ->
              case writeWord8Array# mba (i +# 1#) (wordToWord8# (or# 0x80## (and# 0x3F## (uncheckedShiftRL# w 12#)))) s1 of { s2 ->
              case writeWord8Array# mba (i +# 2#) (wordToWord8# (or# 0x80## (and# 0x3F## (uncheckedShiftRL# w  6#)))) s2 of { s3 ->
              case writeWord8Array# mba (i +# 3#) (wordToWord8# (or# 0x80## (and# 0x3F## (                  w    )))) s3 of { s4 ->
                  loop mba (i +# 4#) cs s4
              }}}}



-- LOOKING INSIDE


contains :: Word8 -> String -> Bool
contains (W8# w) (String ba) =
    loop 0#
  where
    !len = sizeofByteArray# ba

    loop i =
      if isTrue# (i <# len) then
        if isTrue# (eqWord8# w (indexWord8Array# ba i))
        then True
        else loop (i +# 1#)
      else
        False


-- | @startsWith prefix string@. The length first: a string shorter than the prefix may end its heap block, and reading
-- past it can segfault.
{-# INLINE startsWith #-}
startsWith :: String -> String -> Bool
startsWith (String prefix) (String ba) =
  let
    !len = sizeofByteArray# prefix
  in
  isTrue# (len <=# sizeofByteArray# ba)
  &&
  isTrue# (0# ==# compareByteArrays# prefix 0# ba 0# len)


-- | the string without its first bytes (which it must have)
dropBytes :: Int -> String -> String
dropBytes (I# n) (String ba) =
  runST $ ST $ \s0 ->
    case newByteArray# len              s0 of { (# s1, mba #) ->
    case copyByteArray# ba n mba 0# len s1 of {    s2         ->
    case unsafeFreezeByteArray# mba     s2 of { (# s3, ba' #) ->
      (# s3, String ba' #)
    }}}
  where
    len = sizeofByteArray# ba -# n



-- CS-2: places in a long text (Firmiana.Mono.CGen.Items)


-- | the byte at a place, -1 outside
{-# INLINE byteAt #-}
byteAt :: String -> Int -> Int
byteAt (String ba) (I# i) =
  if isTrue# (i >=# 0#) && isTrue# (i <# sizeofByteArray# ba)
    then I# (word2Int# (word8ToWord# (indexWord8Array# ba i)))
    else -1


-- | the bytes from one place up to another, both inside
slice :: String -> Int -> Int -> String
slice (String ba) (I# from) (I# to) =
  runST $ ST $ \s0 ->
    case newByteArray# len                 s0 of { (# s1, mba #) ->
    case copyByteArray# ba from mba 0# len s1 of {    s2         ->
    case unsafeFreezeByteArray# mba        s2 of { (# s3, ba' #) ->
      (# s3, String ba' #)
    }}}
  where
    len = to -# from


-- | the first place of a byte from a place on, -1 if there is none
findByte :: String -> Int -> Int -> Int
findByte string from byte =
  go from
  where
    go i
      | i >= size string = -1
      | byteAt string i == byte = i
      | otherwise = go (i + 1)



-- BUILDING NAMES


-- | three bytes before the string
{-# INLINE prepend3 #-}
prepend3 :: Word8 -> Word8 -> Word8 -> String -> String
prepend3 (W8# a) (W8# b) (W8# c) (String ba) =
  let
    len = sizeofByteArray# ba
  in
  runST $ ST $ \s0 ->
    case newByteArray# (3# +# len)       s0 of { (# s1, mba #) ->
    case writeWord8Array# mba 0# a       s1 of {    s2         ->
    case writeWord8Array# mba 1# b       s2 of {    s3         ->
    case writeWord8Array# mba 2# c       s3 of {    s4         ->
    case copyByteArray# ba 0# mba 3# len s4 of {    s5         ->
    case unsafeFreezeByteArray# mba      s5 of { (# s6, ba' #) ->
      (# s6, String ba' #)
    }}}}}}


fromBytes :: [Word8] -> String
fromBytes words0 =
  runST $ ST $ \s0 ->
    case newByteArray# len          s0 of { (# s1, mba #) ->
    case loop mba 0# words0         s1 of {    s2         ->
    case unsafeFreezeByteArray# mba s2 of { (# s3, ba  #) ->
      (# s3, String ba #)
    }}}
  where
    !(I# len) = List.length words0

    loop mba i list s0 =
      case list of
        []         -> s0
        W8# w : ws ->
          case writeWord8Array# mba i w s0 of
            s1 -> loop mba (i +# 1#) ws s1


-- | `_v0`, `_v1`, ... (the local names of Optimize.Names)
varIndexed :: Int -> String
varIndexed index =
  runST $ ST $ \s0 ->
    case newByteArray# len                        s0 of { (# s1, mba #) ->
    case writeWord8Array# mba 0# 0x5F#Word8 {-_-} s1 of {    s2         ->
    case writeWord8Array# mba 1# 0x76#Word8 {-v-} s2 of {    s3         ->
    case loop mba len index                       s3 of {    s4         ->
    case unsafeFreezeByteArray# mba               s4 of { (# s5, ba #) ->
      (# s5, String ba #)
    }}}}}
  where
    !(I# len) = 2 + varIndexSize index

    loop mba oldOffset n s0 =
      case writeWord8Array# mba newOffset w s0 of
        s1 ->
          if q <= 0
          then s1
          else loop mba newOffset q s1
      where
        (q,r) = quotRem n 10
        !newOffset = oldOffset -# 1#
        !(W8# w) = 0x30 + fromIntegral r


varIndexSize :: Int -> Int
varIndexSize n
  | n < 10  = 1
  | n < 100 = 2
  | True    = ceiling (logBase 10 (fromIntegral n + 1) :: Float)


-- | `a`, ..., `z`, then `a1`, `b1`, ... (the type variables of AST.Prim.TypeVar)
letterName :: Int -> String
letterName index@(I# i) =
  if index < 26
  then
    runST (ST (\s0 ->
      case newByteArray# 1#                                  s0 of { (# s1, mba #) ->
      case putWord8# mba 0# (plusWord# 0x61## (int2Word# i)) s1 of {    s2         ->
      case unsafeFreezeByteArray# mba                        s2 of { (# s3, ba  #) ->
        (# s3, String ba #)
      }}}
    ))
  else
    runST (ST (\s0 ->
      let
        !(extra, I# ltr) = quotRem index 26
        !(I# len)        = 1 + getIndexSize extra
      in
      case newByteArray# len                                   s0 of { (# s1, mba #) ->
      case putWord8# mba 0# (plusWord# 0x61## (int2Word# ltr)) s1 of {    s2         ->
      case writeDigitsAtEnd mba len extra                      s2 of {    s3         ->
      case unsafeFreezeByteArray# mba                          s3 of { (# s4, ba  #) ->
        (# s4, String ba #)
      }}}}
    ))


-- | the name followed by the number, with `_` between them if the name ends in a digit; the name itself at 0
indexed :: String -> Int -> String
indexed string@(String name) index =
  if index <= 0
  then string
  else
    let
      len = sizeofByteArray# name
      end = indexWord8Array# name (len -# 1#)
    in
    if isTrue# (leWord8# 0x30#Word8 end) && isTrue# (leWord8# end 0x39#Word8)
    then
      runST $ ST $ \s0 ->
        let
          !(I# size_) = I# len + 1 + getIndexSize index
        in
        case newByteArray# size_               s0 of { (# s1, mba #) ->
        case copyByteArray# name 0# mba 0# len s1 of {    s2         ->
        case putWord8# mba len 0x5F## {-_-}    s2 of {    s3         ->
        case writeDigitsAtEnd mba size_ index  s3 of {    s4         ->
        case unsafeFreezeByteArray# mba        s4 of { (# s5, ba  #) ->
          (# s5, String ba #)
        }}}}}
    else
      runST $ ST $ \s0 ->
        let
          !(I# size_) = I# len + getIndexSize index
        in
        case newByteArray# size_               s0 of { (# s1, mba #) ->
        case copyByteArray# name 0# mba 0# len s1 of {    s2         ->
        case writeDigitsAtEnd mba size_ index  s2 of {    s3         ->
        case unsafeFreezeByteArray# mba        s3 of { (# s4, ba  #) ->
          (# s4, String ba #)
        }}}}


{-# INLINE putWord8# #-}
putWord8# :: MutableByteArray# s -> Int# -> Word# -> State# s -> State# s
putWord8# mba off w s =
  writeWord8Array# mba off (wordToWord8# w) s


getIndexSize :: Int -> Int
getIndexSize n
  | n < 10    = 1
  | n < 100   = 2
  | n < 1000  = 3
  | n < 10000 = 4
  | otherwise = loop (div n 10000) 4
  where
    loop x size_
      | x < 10    = size_ + 1
      | x < 100   = size_ + 2
      | x < 1000  = size_ + 3
      | x < 10000 = size_ + 4
      | otherwise = loop (div x 10000) (size_ + 4)


writeDigitsAtEnd :: MutableByteArray# s -> Int# -> Int -> State# s -> State# s
writeDigitsAtEnd mba oldOffset n s0 =
  let
    (q,r)      = quotRem n 10
    !newOffset = oldOffset -# 1#
    !(I# i)    = 0x30 + r
  in
  case putWord8# mba newOffset (int2Word# i) s0 of
    s1 ->
      if q <= 0
      then s1
      else writeDigitsAtEnd mba newOffset q s1



-- JOIN


{-# INLINE join #-}
join :: String -> Word8 -> String -> String
join ba1 (W8# w) ba2 =
  join# ba1 w ba2


{-# INLINE join# #-}
join# :: String -> Word8# -> String -> String
join# (String ba1) w (String ba2) =
  runST $ ST $ \s0 ->
    case newByteArray# (len1 +# 1# +# len2)          s0 of { (# s1, mba #) ->
    case copyByteArray# ba1 0# mba 0# len1           s1 of {    s2         ->
    case writeWord8Array# mba len1 w                 s2 of {    s3         ->
    case copyByteArray# ba2 0# mba (len1 +# 1#) len2 s3 of {    s4         ->
    case unsafeFreezeByteArray# mba                  s4 of { (# s5, ba  #) ->
      (# s5, String ba #)
    }}}}}
  where
    !len1 = sizeofByteArray# ba1
    !len2 = sizeofByteArray# ba2



-- SPLIT


{-# INLINE split #-}
split :: Word8 -> String -> [String]
split (W8# sep) str =
  split# sep str


split# :: Word8# -> String -> [String]
split# sep (String ba) =
    go 0# (findDividers sep ba 0# len [])
  where
    !len = sizeofByteArray# ba

    go start offsets =
      case offsets of
        []        -> [ unsafeSlice ba start len ]
        I# o : os -> unsafeSlice ba start o : go (o +# 1#) os


findDividers :: Word8# -> ByteArray# -> Int# -> Int# -> [Int] -> [Int]
findDividers sep ba i len revOffsets =
  if isTrue# (i <# len) then
    findDividers sep ba (i +# 1#) len $
      if isTrue# (eqWord8# sep (indexWord8Array# ba i))
      then I# i : revOffsets
      else revOffsets
  else
    reverse revOffsets


unsafeSlice :: ByteArray# -> Int# -> Int# -> String
unsafeSlice ba start end =
  if isTrue# (start ==# end)
  then empty
  else
    runST $ ST $ \s0 ->
      case newByteArray# len                  s0 of { (# s1, mba #) ->
      case copyByteArray# ba start mba 0# len s1 of {    s2         ->
      case unsafeFreezeByteArray# mba         s2 of { (# s3, str #) ->
        (# s3, String str #)
      }}}
  where
    !len = end -# start



-- WRITE CHARS


writeChars :: Addr# -> [Char] -> IO ()
writeChars addr0 chars0 =
  IO $ \s0 ->
    case loop addr0 chars0 s0 of
      s1 -> (# s1, () #)
  where
    loop addr chars s0 =
      case chars of
        [] ->
          s0

        (C# c):cs ->
          let
            !w = int2Word# (ord# c)
          in
          if isTrue# (ltWord# w 0x80##) then
              case writeWord8OffAddr# addr 0# (wordToWord8# w) s0 of { s1 ->
                  loop (plusAddr# addr 1#) cs s1
              }

          else if isTrue# (ltWord# w 0x800##) then
              case writeWord8OffAddr# addr 0# (wordToWord8# (or# 0xC0## (            (uncheckedShiftRL# w 6#)))) s0 of { s1 ->
              case writeWord8OffAddr# addr 1# (wordToWord8# (or# 0x80## (and# 0x3F## (                  w   )))) s1 of { s2 ->
                  loop (plusAddr# addr 2#) cs s2
              }}

          else if isTrue# (ltWord# w 0x10000##) then
              case writeWord8OffAddr# addr 0# (wordToWord8# (or# 0xE0## (            (uncheckedShiftRL# w 12#)))) s0 of { s1 ->
              case writeWord8OffAddr# addr 1# (wordToWord8# (or# 0x80## (and# 0x3F## (uncheckedShiftRL# w  6#)))) s1 of { s2 ->
              case writeWord8OffAddr# addr 2# (wordToWord8# (or# 0x80## (and# 0x3F## (                  w    )))) s2 of { s3 ->
                  loop (plusAddr# addr 3#) cs s3
              }}}

          else
              case writeWord8OffAddr# addr 0# (wordToWord8# (or# 0xF0## (            (uncheckedShiftRL# w 18#)))) s0 of { s1 ->
              case writeWord8OffAddr# addr 1# (wordToWord8# (or# 0x80## (and# 0x3F## (uncheckedShiftRL# w 12#)))) s1 of { s2 ->
              case writeWord8OffAddr# addr 2# (wordToWord8# (or# 0x80## (and# 0x3F## (uncheckedShiftRL# w  6#)))) s2 of { s3 ->
              case writeWord8OffAddr# addr 3# (wordToWord8# (or# 0x80## (and# 0x3F## (                  w    )))) s3 of { s4 ->
                  loop (plusAddr# addr 4#) cs s4
              }}}}



-- GET WIDTHS


getWidths :: [Char] -> Int
getWidths chars =
  List.sum (List.map getWidth chars)


{-# INLINE getWidth #-}
getWidth :: Char -> Int
getWidth char
  | code < 0x80    = 1
  | code < 0x800   = 2
  | code < 0x10000 = 3
  | otherwise      = 4
  where
    code = Char.ord char



-- INSTANCES


instance Eq String where
  (==) = equal

instance Ord String where
  compare = compareFast


{-# INLINE equal #-}
equal :: String -> String -> Bool
equal (String ba1) (String ba2) =
  Bytes.equal ba1 ba2


{-# INLINE compareLexical #-}
compareLexical :: String -> String -> Ordering
compareLexical (String ba1) (String ba2) =
  Bytes.compareLexical ba1 ba2


{-# INLINE compareFast #-}
compareFast :: String -> String -> Ordering
compareFast (String ba1) (String ba2) =
  Bytes.compareFast ba1 ba2



-- TO BYTESTRING


toByteString :: String -> IO BS.ByteString
toByteString (String ba) =
  IO $ \s0 ->
    case newPinnedByteArray#         len s0 of { (# s1, mba #) ->
    case copyByteArray# ba 0# mba 0# len s1 of {    s2         ->
    case mutableByteArrayContents# mba      of {        addr   ->
      (# s2, BS.BS (ForeignPtr addr (PlainPtr mba)) (I# len) #)
    }}}
  where
    !len = sizeofByteArray# ba



-- TO CHARS


toChars :: String -> [Char]
toChars (String ba) =
  addSlice ba 0# (sizeofByteArray# ba) []



-- ADD SLICE


addSlice :: ByteArray# -> Int# -> Int# -> [Char] -> [Char]
addSlice ba offset len chars =
    go offset
  where
    go i =
      if isTrue# (i >=# len)
      then chars
      else
        let
          !w = getWord8 ba i
          !(# char, width #)
            | isTrue# (ltWord# w 0xC0##) = (# C# (chr# (word2Int# w)), 1# #)
            | isTrue# (ltWord# w 0xE0##) = (# chr2 ba i w, 2# #)
            | isTrue# (ltWord# w 0xF0##) = (# chr3 ba i w, 3# #)
            | True                       = (# chr4 ba i w, 4# #)
        in
        char : go (i +# width)


{-# INLINE chr2 #-}
chr2 :: ByteArray# -> Int# -> Word# -> Char
chr2 ba i w1 =
  let
    !w2 = getWord8 ba (i +# 1#)
    !c1 = uncheckedShiftL# (and# 0x3F## w1) 6#
    !c2 = and# 0x3F## w2
  in
  C# (chr# (word2Int# (or# c1 c2)))


{-# INLINE chr3 #-}
chr3 :: ByteArray# -> Int# -> Word# -> Char
chr3 ba i w1 =
  let
    !w2 = getWord8 ba (i +# 1#)
    !w3 = getWord8 ba (i +# 2#)
    !c1 = uncheckedShiftL# (and# 0x0F## w1) 12#
    !c2 = uncheckedShiftL# (and# 0x3F## w2) 6#
    !c3 = and# 0x3F## w3
  in
  C# (chr# (word2Int# (or# c1 (or# c2 c3))))


{-# INLINE chr4 #-}
chr4 :: ByteArray# -> Int# -> Word# -> Char
chr4 ba i w1 =
  let
    !w2 = getWord8 ba (i +# 1#)
    !w3 = getWord8 ba (i +# 2#)
    !w4 = getWord8 ba (i +# 3#)
    !c1 = uncheckedShiftL# (and# 0x07## w1) 18#
    !c2 = uncheckedShiftL# (and# 0x3F## w2) 12#
    !c3 = uncheckedShiftL# (and# 0x3F## w3) 6#
    !c4 = and# 0x3F## w4
  in
  C# (chr# (word2Int# (or# (or# c1 c2) (or# c3 c4))))


{-# INLINE getWord8 #-}
getWord8 :: ByteArray# -> Int# -> Word#
getWord8 ba i =
  word8ToWord# (indexWord8Array# ba i)

