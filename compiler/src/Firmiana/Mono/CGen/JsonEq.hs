{-# OPTIONS_GHC -Wall #-}
{-# LANGUAGE PatternGuards #-}
module Firmiana.Mono.CGen.JsonEq
  ( jdEqable
  , jdEqBody
  )
  where


-- R2c-small 5 (R2c finding 5): `==` on two decoders compares the constants of `Json.Decode.succeed` and `null` structurally, as
-- Elm's `_Utils_eq` does on the decoder objects. A constant that is a reference carries the helper of its exact type
-- (runtime/fmn_json.h `fmn_jd_const`): `jdEqBody` is that helper (a word of the closure ABI: a boxed struct is unboxed first, as a
-- borrowed view), `jdEqable` says whether the structural `==` of the C generator exists at the type. At any other type (an opaque
-- kernel type) the constant stays compared by identity, as before.


import qualified Data.Map.Strict as Map
import qualified Data.Set as Set

import Firmiana.Mono.Class
import qualified Firmiana.Mono.Erase as Erase

import Firmiana.Mono.CGen.Base (CG, Info(..), emit, clsOf, ctorsOf, isStringT)
import Firmiana.Mono.CGen.CText (abiClass)
import Firmiana.Mono.CGen.Compare (eqExpr)
import Firmiana.Mono.CGen.Structs (isVectorType)
import Firmiana.Mono.CGen.Values (adapt)


-- | the structural `==` of the C generator is defined at the type
jdEqable :: Info -> MType -> Bool
jdEqable info = go Set.empty
  where
    go seen t
      | Map.member ("eq", t) (iMembers info) = True
      | TyCon tid _ <- t, Set.member ("eq", tid) (iOwn info) = False          -- a written `eq` whose clone is not requested
      -- COMPAT-FIX2, case 7: a type that is held as its one field may hold itself (`type R = R (List R)`), so it is noted as seen too
      | Just (_, f) <- Erase.erasedField (iUnions info) t = Set.member t seen || go (Set.insert t seen) f
      | isStringT t = True
      | otherwise =
          case clsOf info t of
            CRef -> structural seen t
            CStruct _ -> structural seen t
            _ -> True
    structural seen t =
      case t of
        TyTuple ts -> all (go seen) ts
        TyRecord fs -> all (go seen . snd) fs
        TyFun _ _ -> True
        TyCon "ref" [] -> True
        TyCon "elm/core:List.List" [e] -> go seen e
        TyCon "elm/core:Elm.JsArray.JsArray" [e] -> go seen e
        TyCon n [e] | isVectorType info n -> go seen e
        TyCon "elm/core:Dict.Dict" [k, v] -> go seen k && go seen v
        TyCon "elm/json:Json.Encode.Value" [] -> True
        TyCon "elm/json:Json.Decode.Decoder" [_] -> True
        TyCon "elm/bytes:Bytes.Bytes" [] -> True
        TyCon n args
          | Set.member t seen -> True
          | Just ctors <- ctorsOf info n args, Map.member n (iUnions info) -> all (\(_, _, fs) -> all (go (Set.insert t seen)) fs) ctors
        _ -> False


-- | the body of `static uint8_t fmn_jdeq_N(fmn_ref a, fmn_ref b)`: both borrowed
jdEqBody :: Info -> MType -> CG ()
jdEqBody info t =
  do  let c = clsOf info t
          ac = abiClass c
      a <- adapt ac c "a"
      b <- adapt ac c "b"
      e <- eqExpr info t a b
      emit ("return " ++ e ++ ";")
