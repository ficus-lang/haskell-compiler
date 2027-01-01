{-# OPTIONS_GHC -Wall #-}
{-# LANGUAGE PatternGuards #-}
module Firmiana.Mono.CGen.Ports
  ( portEncode
  , portEncBody
  , justOf
  , portDecBody
  )
  where


-- Firmiana.Mono.CGen: the converters of ports.


import Control.Monad (forM, forM_)
import Control.Monad.State.Strict (gets)
import qualified Data.List as List
import qualified Firmiana.Mono.VecStore as VecStore
import Firmiana.Mono.Class
import Firmiana.Mono.FieldOrder (sortFieldsBy)
import Firmiana.Mono.Layout
import qualified Firmiana.Mono.PortFmn as PortFmn

import Firmiana.Mono.CGen.Base (G(..), CG, Info(..), emit, indented, fresh, HKey(..), failUnit, helper, needObj, needClass, clsOf, ctorsOf)
import Firmiana.Mono.CGen.CText (boxedClass, wordSel, wordMk, staticLiteral)
import Firmiana.Mono.CGen.Values (adapt, adaptOwn, variable, allocObj, nullaryOwned, structField, tagOf, fl, readF)
import Firmiana.Mono.CGen.VectorHelpers (vecTag, elemStore, vecRead, vecStoreType, vecDesc)



-- E2 STEP 7: THE CONVERTERS OF PORTS (Elm's Optimize.Port.toEncoder / toDecoder, as C helpers by type)
--
-- Payload types as Elm allows them: Int, Float, Bool, String, Json.Value, (), Maybe, List, tuples and records of these (Array: not yet).
-- Encoding is Elm's: Maybe Nothing is null, a tuple an array, a record an object with its fields in alphabetical order (Elm's
-- `Map.toList`), () null. Decoding is Elm's: Int takes an integral number, Float any number, a tuple an array at least as long, a record
-- an object that has the fields (others are ignored), Maybe is null or the value.

-- | the JSON of a value of type t (borrowed): an owned Json value (inline for the primitives)
portEncode :: MType -> String -> CG String
portEncode t v =
  case t of
    TyCon "elm/core:Basics.Int" [] -> return ("fmn_json_int(" ++ v ++ ")")
    TyCon "elm/core:Basics.Float" [] -> return ("fmn_json_float(" ++ v ++ ")")
    TyCon "elm/core:Basics.Bool" [] -> return ("fmn_json_bool(" ++ v ++ ")")
    TyUnit -> return "fmn_json_null()"
    TyCon "elm/core:String.String" [] -> return ("fmn_dup(" ++ v ++ ")")              -- a String is a Json string
    TyCon "elm/json:Json.Encode.Value" [] -> return ("fmn_dup(" ++ v ++ ")")
    _ | Just s <- PortFmn.sizedOf t -> return (PortFmn.sizedEncode s v)             -- E3c (D5)
    _ -> do { h <- helper (HPortEnc t); return (h ++ "(" ++ v ++ ")") }


portEncBody :: Info -> MType -> CG ()
portEncBody info t =
  case t of
    TyCon "elm/core:List.List" [e] ->
      do  let ec = clsOf info e
              fcs = [boxedClass ec, CRef]
              next = fl fcs 1 ("((" ++ objType fcs ++ " *)p)")
          needObj fcs
          needClass info ec
          emit "int64_t n = 0, i = 0;"
          emit "fmn_ref p, r;"
          emit ("for (p = x; " ++ tagOf "p" ++ " != 0u; p = " ++ next ++ ") n++;")
          emit "r = fmn_ja_new(n, FMN_TAG_VEC_REF);"
          emit ("for (p = x; " ++ tagOf "p" ++ " != 0u; p = " ++ next ++ ") {")
          indented $
            do  emit (objType fcs ++ " *c = (" ++ objType fcs ++ " *)p;")
                ev <- readF fcs 0 "c" ec
                ev' <- variable ec ev
                j <- portEncode e ev'
                emit ("fmn_ja_data(r)[i++].p = " ++ j ++ ";")
          emit "}"
          emit "return r;"
    TyCon "elm/core:Maybe.Maybe" [e] | Just (jt, fe) <- justOf info e ->
      do  let fcs = [boxedClass (clsOf info fe)]
          needObj fcs
          emit ("if (" ++ tagOf "x" ++ " == " ++ show jt ++ "u) {")
          indented $
            do  emit (objType fcs ++ " *o = (" ++ objType fcs ++ " *)x;")
                v <- readF fcs 0 "o" (clsOf info fe)
                v' <- variable (clsOf info fe) v
                j <- portEncode fe v'
                emit ("return " ++ j ++ ";")
          emit "}"
          emit "return fmn_json_null();"
    -- E3a (D6): an Array is a JSON array, as Elm's Json.Encode.array (its elements in order: the tree, then the tail)
    TyCon "elm/core:Array.Array" [e] | clsOf info t == CRef ->
      do  let ec = clsOf info e
              afcs = [CI64, CI64, CRef, CRef]
          needObj afcs
          needClass info ec
          emit "int64_t i, n;"
          emit "fmn_word *ws;"
          emit "fmn_ref r;"
          emit (objType afcs ++ " *a = (" ++ objType afcs ++ " *)x;")
          emit ("n = " ++ fl afcs 0 "a" ++ ";")
          emit ("ws = fmn_port_array_words(" ++ fl afcs 2 "a" ++ ", " ++ fl afcs 3 "a" ++ ", n);")
          emit "r = fmn_ja_new(n, FMN_TAG_VEC_REF);"
          emit "for (i = 0; i < n; i++) {"
          indented $
            do  ev <- adapt (boxedClass ec) ec ("ws[i]" ++ wordSel ec)
                ev' <- variable ec ev
                j <- portEncode e ev'
                emit ("fmn_ja_data(r)[i].p = " ++ j ++ ";")
          emit "}"
          emit "free(ws);"
          emit "return r;"
    -- E3d (D9): a Vector of fixed width numbers is the vector object itself (a raw node, zero copy for 8 byte kinds)
    _ | Just e <- PortFmn.vectorElem t, Just k <- PortFmn.rawElem e ->
          emit ("return fmn_pv_vec_out(x, " ++ k ++ ");")
    -- E3c (D6): any other Vector is a JSON array of its elements, as an Array
    _ | Just e <- PortFmn.vectorElem t ->
      do  let ec = clsOf info e
          needClass info ec
          emit "int64_t i, n = FMN_VECTOR_LEN(x);"
          emit "fmn_ref r = fmn_ja_new(n, FMN_TAG_VEC_REF);"
          emit "for (i = 0; i < n; i++) {"
          indented $
            do  j <- portEncode e (vecRead info e "x" "i")
                emit ("fmn_ja_data(r)[i].p = " ++ j ++ ";")
          emit "}"
          emit "return r;"
    TyTuple ts ->
      do  emit ("fmn_ref r = fmn_ja_new(" ++ show (length ts) ++ ", FMN_TAG_VEC_REF);")
          forM_ (zip [0 :: Int ..] ts) $ \(i, ty) ->
            do  v <- structField info (clsOf info t) ty i "x"
                v' <- variable (clsOf info ty) v
                j <- portEncode ty v'
                emit ("fmn_ja_data(r)[" ++ show i ++ "].p = " ++ j ++ ";")
          emit "return r;"
    -- the fields in the order of Elm's `Map.toList` over field names (AST.Prim.Name: by length, then by bytes), as Elm's encoder
    -- builds the object: {"name":..,"pair":..,"tags":..,"score":..}
    TyRecord fs ->
      do  let n = show (length fs)
              elmOrder = sortFieldsBy (fst . snd) (zip [0 :: Int ..] fs)
          emit ("fmn_ref k = fmn_ja_new(" ++ n ++ ", FMN_TAG_VEC_REF), v = fmn_ja_new(" ++ n ++ ", FMN_TAG_VEC_REF);")
          forM_ (zip [0 :: Int ..] elmOrder) $ \(slot, (i, (name, ty))) ->
            do  key <- staticLiteral name
                emit ("FMN_RC_DUP(" ++ key ++ ");")
                emit ("fmn_ja_data(k)[" ++ show slot ++ "].p = " ++ key ++ ";")
                fv <- structField info (clsOf info t) ty i "x"
                fv' <- variable (clsOf info ty) fv
                j <- portEncode ty fv'
                emit ("fmn_ja_data(v)[" ++ show slot ++ "].p = " ++ j ++ ";")
          emit "return fmn_json_obj_new(k, v);"
    _ ->
      do  failUnit ("a port of type " ++ mtypeText t ++ " (the C generator converts Int, Float, Bool, String, Json.Value, (), Maybe, List, Array, tuples, records, and in a .fmn module the sized types, Float32 and Vector)")
          emit "return fmn_json_null();"


-- | Just's tag and field type in Maybe t
justOf :: Info -> MType -> Maybe (Int, MType)
justOf info e =
  case ctorsOf info "elm/core:Maybe.Maybe" [e] of
    Just ctors | [(tag, f)] <- [ (tg, f) | (_, tg, [f]) <- ctors ] -> Just (tag, f)
    _ -> Nothing


portDecBody :: Info -> MType -> CG ()
portDecBody info t =
  case t of
    TyCon "elm/core:Basics.Int" [] ->
      do  emit "if (j->tag == FMN_TAG_JINT) { *out = ((fmn_jint *)j)->i; return 1; }"
          -- L21, as Json.Decode.int (fmn_jd_run) and the slow path: a whole number below 2^63 in size
          emit "if (j->tag == FMN_TAG_JFLOAT) { double d = ((fmn_jfloat *)j)->d; if (d >= -9223372036854775808.0 && d < 9223372036854775808.0 && d == (double)(int64_t)d) { *out = (int64_t)d; return 1; } }"
          emit "return 0;"
    TyCon "elm/core:Basics.Float" [] ->
      do  emit "if (j->tag == FMN_TAG_JINT) { *out = (double)((fmn_jint *)j)->i; return 1; }"
          emit "if (j->tag == FMN_TAG_JFLOAT) { *out = ((fmn_jfloat *)j)->d; return 1; }"
          emit "if (j->tag == FMN_TAG_JUINT) { *out = (double)((fmn_juint *)j)->u; return 1; }    /* E3c (D5): the double it parses to */"
          emit "return 0;"
    TyCon "elm/core:Basics.Bool" [] -> emit "if (j->tag != FMN_TAG_JBOOL) return 0;" >> emit "*out = ((fmn_jbool *)j)->b;" >> emit "return 1;"
    TyCon "elm/core:String.String" [] -> emit "if (j->tag != FMN_TAG_STRING) return 0;" >> emit "FMN_RC_DUP(j);" >> emit "*out = j;" >> emit "return 1;"
    -- E3b (D11): JavaScript's undefined (flags not given) never enters a Json.Value
    -- E3c, E3d: a JUINT node or a raw vector node of the host becomes what Json.Decode sees (runtime/fmn_ports_fmn.h fmn_pv_plain)
    TyCon "elm/json:Json.Encode.Value" [] -> emit "if (j->tag == FMN_TAG_JUNDEF) return 0;" >> emit "*out = fmn_pv_plain(j);" >> emit "return 1;"
    TyUnit -> emit "if (j->tag != FMN_TAG_JNULL) return 0;" >> emit "*out = 0;" >> emit "return 1;"
    TyCon "elm/core:List.List" [e] ->
      do  let ec = clsOf info e
          needClass info ec
          needObj [boxedClass ec, CRef]          -- E3a review F1: the cons cell, which the program may not build anywhere else
          d <- helper (HPortDec e)
          emit "int64_t i;"
          emit "fmn_ref acc;"
          emit "if (j->tag != FMN_TAG_VEC_REF) return 0;"
          emit "i = fmn_json_len(j);"
          emit "acc = fmn_nil();"
          emit "while (i-- > 0) {"
          indented $
            do  emit (classType ec ++ " ev;")
                emit ("if (!" ++ d ++ "(fmn_json_at(j, i), &ev)) { FMN_RC_DROP(acc); return 0; }")
                ev' <- adaptOwn ec (boxedClass ec) "ev"
                c <- allocObj [boxedClass ec, CRef] 1 [ev', "acc"]
                emit ("acc = " ++ c ++ ";")
          emit "}"
          emit "*out = acc;"
          emit "return 1;"
    -- E3a (D6): Json.Decode.array: the elements decoded in order, then Elm's Array.fromList (runtime/fmn_ports.h)
    TyCon "elm/core:Array.Array" [e] | clsOf info t == CRef ->
      do  let ec = clsOf info e
              bc = boxedClass ec
              afcs = [CI64, CI64, CRef, CRef]
          needObj afcs
          needClass info ec
          d <- helper (HPortDec e)
          emit "int64_t i, n, alen, ashift;"
          emit "fmn_ref atree, atail;"
          emit "fmn_word *xs;"
          emit "if (j->tag != FMN_TAG_VEC_REF) return 0;"
          emit "n = fmn_json_len(j);"
          emit "xs = (fmn_word *)malloc((size_t)(n + 1) * sizeof(fmn_word));"
          emit "if (xs == NULL) fmn_oom();"
          emit "for (i = 0; i < n; i++) {"
          indented $
            do  emit (classType ec ++ " ev;")
                emit ("if (!" ++ d ++ "(fmn_json_at(j, i), &ev)) { " ++ (if bc == CRef then "int64_t k; for (k = 0; k < i; k++) FMN_RC_DROP(xs[k].p); " else "") ++ "free(xs); return 0; }")
                ev' <- adaptOwn ec bc "ev"
                emit ("xs[i] = " ++ wordMk bc ev' ++ ";")
          emit "}"
          emit ("fmn_port_array_build(xs, n, " ++ vecTag ec ++ ", &alen, &ashift, &atree, &atail);")
          emit "free(xs);"
          o <- allocObj afcs 0 ["alen", "ashift", "atree", "atail"]
          emit ("*out = " ++ o ++ ";")
          emit "return 1;"
    _ | Just s <- PortFmn.sizedOf t -> emit (PortFmn.sizedDecode s)                -- E3c (D5): range checked
    -- E3c, E3d: a JSON array of the elements, or (fixed width numbers) a raw vector node of the same element kind (D9, D10)
    _ | Just e <- PortFmn.vectorElem t ->
      do  let ec = clsOf info e
              ty = classType ec
          needClass info ec
          desc <- vecDesc info ec
          d <- helper (HPortDec e)
          case PortFmn.rawElem e of
            Just k -> emit ("if (j->tag == FMN_TAG_HV_VEC) return fmn_pv_vec_in(j, " ++ k ++ ", out);")
            Nothing -> return ()
          emit "int64_t i, n;"
          emit "fmn_ref r;"
          emit "if (j->tag != FMN_TAG_VEC_REF) return 0;"
          emit "n = fmn_json_len(j);"
          emit ("r = fmn_vector_new(n, (uint32_t)sizeof(" ++ vecStoreType info e ++ "), " ++ desc ++ ");")
          emit "for (i = 0; i < n; i++) {"
          indented $
            do  emit (ty ++ " ev;")
                emit ("if (!" ++ d ++ "(fmn_json_at(j, i), &ev)) { FMN_VECTOR_LEN(r) = i; FMN_RC_DROP(r); return 0; }")
                emit ("FMN_VECTOR_AT(r, " ++ vecStoreType info e ++ ", i) = " ++ VecStore.toStore (elemStore info e) "ev" ++ ";")
          emit "}"
          emit "FMN_VECTOR_LEN(r) = n;"
          emit "*out = r;"
          emit "return 1;"
    TyCon "elm/core:Maybe.Maybe" [e] | Just (jt, fe) <- justOf info e, Just ctors <- ctorsOf info "elm/core:Maybe.Maybe" [e]
                                     , [nt] <- [ tg | (_, tg, []) <- ctors ] ->
      do  let fc = clsOf info fe
          needClass info fc
          needObj [boxedClass fc]                -- E3a review F1: the Just cell (as the cons cell of the List branch)
          d <- helper (HPortDec fe)
          emit "if (j->tag == FMN_TAG_JNULL) {"
          indented $
            do  nothing <- nullaryOwned nt
                emit ("*out = " ++ nothing ++ ";")
                emit "return 1;"
          emit "}"
          emit "{"
          indented $
            do  emit (classType fc ++ " v;")
                emit ("if (!" ++ d ++ "(j, &v)) return 0;")
                vb <- adaptOwn fc (boxedClass fc) "v"
                o <- allocObj [boxedClass fc] jt [vb]
                emit ("*out = " ++ o ++ ";")
                emit "return 1;"
          emit "}"
    TyTuple ts ->
      do  emit ("if (j->tag != FMN_TAG_VEC_REF || fmn_json_len(j) < " ++ show (length ts) ++ ") return 0;")
          vs <- parts [ ("fmn_json_at(j, " ++ show i ++ ")", ty, i) | (i, ty) <- zip [0 :: Int ..] ts ]
          emit ("*out = (" ++ classType (clsOf info t) ++ "){ " ++ List.intercalate ", " vs ++ " };")
          emit "return 1;"
    -- COMPAT-FIX1 (3): Elm decodes the empty record with `Json.Decode.succeed {}`: any value, and C99 has no empty condition or
    -- initializer
    TyRecord [] ->
      do  emit "(void)j;"
          emit ("*out = (" ++ classType (clsOf info t) ++ "){ 0 };")
          emit "return 1;"
    TyRecord fs ->
      do  emit "fmn_ref keys, vals;"
          emit "if (j->tag != FMN_TAG_JOBJ) return 0;"
          emit "keys = ((fmn_jobj *)j)->keys; vals = ((fmn_jobj *)j)->vals;"
          srcs <- forM (zip [0 :: Int ..] fs) $ \(i, (name, ty)) ->
            do  key <- staticLiteral name
                emit ("int64_t k" ++ show i ++ " = fmn_json_find_key(keys, " ++ key ++ ");")
                return ("fmn_json_at(vals, k" ++ show i ++ ")", ty, i)
          emit ("if (" ++ List.intercalate " || " [ "k" ++ show i ++ " < 0" | (_, _, i) <- srcs ] ++ ") return 0;")
          vs <- parts srcs
          emit ("*out = (" ++ classType (clsOf info t) ++ "){ " ++ List.intercalate ", " vs ++ " };")
          emit "return 1;"
    _ ->
      do  failUnit ("a port of type " ++ mtypeText t ++ " (the C generator converts Int, Float, Bool, String, Json.Value, (), Maybe, List, Array, tuples, records, and in a .fmn module the sized types, Float32 and Vector)")
          emit "return 0;"
  where
    -- the parts of a struct (field i of the struct class: a nested struct is held boxed), decoded in order; a failure releases the
    -- parts decoded before it
    parts srcs =
      do  rcMode <- gets gRc
          let fieldCls i = case clsOf info t of { CStruct fcs | i < length fcs -> fcs !! i; _ -> CRef }
              go done [] = return (reverse done)
              go done ((src, ty, i) : rest) =
                do  let c = clsOf info ty
                    needClass info c
                    d <- helper (HPortDec ty)
                    v <- fresh "pv"
                    emit (classType c ++ " " ++ v ++ ";")
                    let drops = if rcMode then concat [ [ "fmn_drop(" ++ p ++ ");" | p <- refPaths dc dv ] | (dv, dc) <- done ] else []
                    emit ("if (!" ++ d ++ "(" ++ src ++ ", &" ++ v ++ ")) { " ++ concat drops ++ " return 0; }")
                    v' <- adaptOwn c (fieldCls i) v
                    fv <- if v' == v then return v else do { w <- fresh "pw"; emit (classType (fieldCls i) ++ " " ++ w ++ " = " ++ v' ++ ";"); return w }
                    go ((fv, fieldCls i) : done) rest
          map fst <$> go [] srcs
