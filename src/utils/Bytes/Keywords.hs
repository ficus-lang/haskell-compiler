{-# LANGUAGE BangPatterns, ForeignFunctionInterface, MagicHash, UnboxedTuples, UnliftedDatatypes, UnliftedFFITypes #-}
-- | Kernel (T5-A2; was part of Parse.Variable): whether a name in a buffer is a keyword. The list is also
-- Parse.Variable.keywordSet.
module Bytes.Keywords
  ( isKeyword
  )
  where


import Foreign.C.Types (CInt(..))
import GHC.Base (UnliftedType)
import GHC.Exts (isTrue#)
import GHC.Prim
import GHC.ST (ST(ST), runST)

import Bytes.Cursor (Pos(..))



-- KEYWORDS
--
-- Keywords are stored in "fast" order (first by length, then by memcmp) to get
-- fastest possible lookups available without a trie.
--
-- PERF try using a trie instead?


data Keywords =
  Keywords (SmallArray# Keyword)


type Keyword :: UnliftedType
data Keyword =
  Keyword Addr# Int#


{-# NOINLINE keywords #-}
keywords :: Keywords
keywords =
  runST $ ST $ \s ->
    case newSmallArray#       14# (Keyword "as"#       2#)  s  of { (# s1, sma #) ->
    case writeSmallArray# sma  1# (Keyword "if"#       2#)  s1 of {    s2         ->
    case writeSmallArray# sma  2# (Keyword "in"#       2#)  s2 of {    s3         ->
    case writeSmallArray# sma  3# (Keyword "of"#       2#)  s3 of {    s4         ->
    case writeSmallArray# sma  4# (Keyword "let"#      3#)  s4 of {    s5         ->
    case writeSmallArray# sma  5# (Keyword "case"#     4#)  s5 of {    s6         ->
    case writeSmallArray# sma  6# (Keyword "else"#     4#)  s6 of {    s7         ->
    case writeSmallArray# sma  7# (Keyword "port"#     4#)  s7 of {    s8         ->
    case writeSmallArray# sma  8# (Keyword "then"#     4#)  s8 of {    s9         ->
    case writeSmallArray# sma  9# (Keyword "type"#     4#)  s9 of {    s10        ->
    case writeSmallArray# sma 10# (Keyword "where"#    5#) s10 of {    s11        ->
    case writeSmallArray# sma 11# (Keyword "import"#   6#) s11 of {    s12        ->
    case writeSmallArray# sma 12# (Keyword "module"#   6#) s12 of {    s13        ->
    case writeSmallArray# sma 13# (Keyword "exposing"# 8#) s13 of {    s14        ->
    case unsafeFreezeSmallArray# sma s14                       of { (# s15, sa #) ->
      (# s15, Keywords sa #)
    }}}}}}}}}}}}}}}


isKeyword :: Pos -> Pos -> Bool
isKeyword (Pos pos) (Pos end) =
    search 0# (sizeofSmallArray# keywords# -# 1#)
  where
    !(Keywords keywords#) = keywords
    !vlen = minusAddr# end pos

    search lo hi =
      if isTrue# (hi <# lo)
      then False
      else
        let
          !mid = quotInt# (lo +# hi) 2#
        in
        case indexSmallArray# keywords# mid of
          (# Keyword addr len #)
            | isTrue# (vlen <# len) -> search lo (mid -# 1#)
            | isTrue# (vlen ># len) -> search (mid +# 1#) hi
            | otherwise ->
                case memcmp pos addr len of
                  v
                    | v < 0     -> search lo (mid -# 1#)
                    | v > 0     -> search (mid +# 1#) hi
                    | otherwise -> True


foreign import ccall unsafe "string.h memcmp"
  memcmp :: Addr# -> Addr# -> Int# -> CInt
