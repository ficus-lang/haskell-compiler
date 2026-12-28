{-# OPTIONS_GHC -Wall #-}
module Firmiana.Mono.CGen.MapInline
  ( mapped
  )
  where


-- INLINE-1 (docs/notes/INLINE-1.md, bench request 14): the functions that `String.map` calls directly (Firmiana.Mono.CGen.KnownFn) are
-- written `static inline`. The loop of `fmn_us_map_fn` calls its function in three places (ASCII text, the rest after the first result
-- that is not ASCII, other text), and GCC at -O2 writes a function without the word out in place only when it is tiny or called once. With it
-- GCC's own limits still decide, so a long function stays a call. Only this word changes.
--
-- FIRMIANA_NO_MAPINLINE=1 turns it off; a development build has it off.


import qualified Data.Set as Set
import System.Environment (lookupEnv)
import System.IO.Unsafe (unsafePerformIO)

import Firmiana.DevBuild (production)
import Firmiana.Mono.CGen.Base (Info(..))
import Firmiana.Mono.CGen.KnownFn (knownMap)
import Firmiana.Mono.Ir


{-# NOINLINE mapInlineOn #-}
mapInlineOn :: Bool
mapInlineOn = unsafePerformIO (fmap (/= Just "1") (lookupEnv "FIRMIANA_NO_MAPINLINE"))


-- | the functions that a call of String.map in these clones names
mapped :: Info -> [MDef] -> Set.Set CloneId
mapped info clones =
  if production () && mapInlineOn
    then Set.fromList (concatMap (maybe [] calls . mdBody) clones)
    else Set.empty
  where
    calls e =
      case mNode e of
        MCall (MExpr _ (MKernel name _)) args@(MExpr _ (MGlobal c) : _) ->
          case knownMap info name args of
            Just _ -> c : concatMap calls args
            Nothing -> concatMap calls args
        _ -> concatMap calls (children e)
