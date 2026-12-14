{-# OPTIONS_GHC -Wall #-}
{-# LANGUAGE PatternGuards #-}
module Ficus.Mono.LiftObserve
  ( decoderCall
  )
  where


-- INTEG-12 (decision L37, rev 776): `==` on two decoders compares the constants they hold by identity (the documented deviation of
-- tests/lib K-decoder-equality-constants: `D.succeed [ 1 ] == D.succeed [ 1 ]` is False). A lifted, shared `[ 1 ]` would make it True, and
-- the answer would depend on the optimisation. So LIFT-const leaves a call of a Json.Decode kernel and everything below it as written.


import Data.List (isPrefixOf)

import Ficus.Mono.Ir


-- | a call of a Json.Decode kernel
decoderCall :: MExpr -> Bool
decoderCall e =
  case mNode e of
    MCall h _ | MKernel k _ <- mNode h -> "elm/json:Json.Decode." `isPrefixOf` k
    _ -> False
