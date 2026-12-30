{-# OPTIONS_GHC -Wall #-}
{-# LANGUAGE PatternGuards #-}
module Firmiana.Mono.CGen.Helpers
  ( showStmt
  , genHelpers
  )
  where


-- Firmiana.Mono.CGen: generated helper functions (equality, comparison, append, sorts, show, ports).


import Control.Monad (forM_, when)
import Control.Monad.State.Strict (gets, modify')
import qualified Data.List as List
import qualified Data.Map.Strict as Map
import qualified Data.Set as Set
import qualified Firmiana.Mono.VecStore as VecStore
import Firmiana.Mono.Effects (kernelTypeIds)
import Firmiana.Mono.Class
import qualified Firmiana.Mono.VDom as VDom
import Firmiana.Mono.Ir
import Firmiana.Mono.Layout
import qualified Firmiana.Mono.Sized as Sized
import qualified Firmiana.Mono.Derived as Derived
import qualified Firmiana.Mono.Erase as Erase

import Firmiana.Mono.CGen.Base (G(..), CG, Info(..), emit, settle, indented, restart, HKey(..), failUnit, helper, needObj, needClass, clsOf, ctorsOf)
import Firmiana.Mono.CGen.CText (unusedOk, boxedClass, abiClass, wordSel, wordMk)
import Firmiana.Mono.CGen.Structs (isConcType, isLazyType, isVectorType)
import Firmiana.Mono.CGen.Values (sitePre, sitePost, adapt, adaptOwn, dupVars', allocObj, nullaryOwned, structField, tagOf, fl, readF)
import Firmiana.Mono.CGen.VectorHelpers (vecTag, elemStore, vecRead, vecDesc)
import Firmiana.Mono.CGen.Compare (eqExpr, cmpExpr, hashExpr)
import Firmiana.Mono.CGen.JsonEq (jdEqBody)
import Firmiana.Mono.CGen.Ports (portEncBody, portDecBody)



-- statements that print a value of an exact type into the buffer `sb` (a pointer) in Elm's Debug.toString format
showStmt :: Info -> MType -> String -> String -> CG ()
showStmt info t sb v =
  case t of
    TyCon "elm/core:Basics.Int" [] -> emit ("fmn_sb_int(" ++ sb ++ ", " ++ v ++ ");")
    TyCon "elm/core:Basics.Float" [] -> emit ("fmn_sb_float(" ++ sb ++ ", " ++ v ++ ");")
    TyCon n [] | Just sz <- Sized.sizedEnabled (iUnions info) n -> emit (Sized.showC sz sb v)    -- the overlay only (E3c review M1)
    TyCon "elm/core:Char.Char" [] -> emit ("fmn_sb_char(" ++ sb ++ ", " ++ v ++ ");")
    TyCon "elm/core:String.String" [] -> emit ("fmn_sb_string(" ++ sb ++ ", " ++ v ++ ");")
    TyCon "elm/core:Basics.Bool" [] -> emit ("fmn_sb_puts(" ++ sb ++ ", " ++ v ++ " ? \"True\" : \"False\");")
    TyUnit -> emit ("fmn_sb_puts(" ++ sb ++ ", \"()\");")
    TyFun _ _ -> emit ("fmn_sb_puts(" ++ sb ++ ", \"<function>\");")
    TyCon n _ | isLazyType info n -> emit ("(void)" ++ v ++ "; fmn_sb_puts(" ++ sb ++ ", \"<function>\");")     -- LAZY-1a: a cell is a closure in JavaScript
    -- Json values and decoders print as Elm's `<internals>`, Bytes as `<3 bytes>` (decision L29)
    TyCon "elm/json:Json.Encode.Value" [] -> emit ("fmn_sb_puts(" ++ sb ++ ", \"<internals>\");")
    TyCon "elm/json:Json.Decode.Decoder" [_] -> emit ("fmn_sb_puts(" ++ sb ++ ", \"<internals>\");")
    TyCon n [_] | n `elem` VDom.vdomTypeNames -> emit ("fmn_sb_puts(" ++ sb ++ ", \"<internals>\");")      -- DOM-a: as Elm
    TyCon "elm/regex:Regex.Regex" [] -> emit ("fmn_sb_puts(" ++ sb ++ ", \"{}\");")      -- as Elm (decision L29)
    -- WEB-file: Elm's `<` ++ the file's name ++ `>` (runtime/fmn_file.h)
    TyCon "elm/file:File.File" [] ->
      emit ("{ fmn_ref n_ = fmn_file_name(" ++ v ++ "); fmn_sb_puts(" ++ sb ++ ", \"<\"); fmn_sb_putn(" ++ sb ++ ", FMN_STR(n_)->data, FMN_STR(n_)->len); fmn_sb_puts(" ++ sb ++ ", \">\"); FMN_RC_DROP(n_); }")
    -- E2: the platform's kernel types (a process id, a task, a command, a router) print as Elm's `<internals>`
    TyCon n _ | n `elem` kernelTypeIds -> emit ("fmn_sb_puts(" ++ sb ++ ", \"<internals>\");")
    -- T1a-2 (O7): the handles of Concurrent likewise
    TyCon n _ | isConcType info n -> emit ("fmn_sb_puts(" ++ sb ++ ", \"<internals>\");")
    TyCon "elm/bytes:Bytes.Bytes" [] ->
      do  emit ("fmn_sb_puts(" ++ sb ++ ", \"<\");")
          emit ("fmn_sb_int(" ++ sb ++ ", fmn_bytes_width(" ++ v ++ "));")
          emit ("fmn_sb_puts(" ++ sb ++ ", \" bytes>\");")
    _ -> do { h <- helper (HShow t); emit (h ++ "(" ++ sb ++ ", " ++ v ++ ");") }


-- keep only the layouts no clone defines (done when the extras are written)
genHelpers :: Info -> CG ()
genHelpers info =
  do  pending <- gets gPending
      case pending of
        [] ->
          modify' (\g -> g { gExtraObjs = Set.difference (gExtraObjs g) (iObjs info), gExtraStructs = Set.difference (gExtraStructs g) (iStructs info) })
        (k, n) : rest ->
          do  modify' (\g -> g { gPending = rest, gWhere = n })
              restart
              genHelper info k n
              settle
              genHelpers info


genHelper :: Info -> HKey -> String -> CG ()
genHelper info k name =
  case k of
    HEq t -> withProto ("static uint8_t " ++ name ++ "(" ++ classType (clsOf info t) ++ " a, " ++ classType (clsOf info t) ++ " b)") (needClass info (clsOf info t) >> eqBody t)
    HCmp t -> withProto ("static int " ++ name ++ "(" ++ classType (clsOf info t) ++ " a, " ++ classType (clsOf info t) ++ " b)") (needClass info (clsOf info t) >> cmpBody t)
    HApp c -> withProto ("static fmn_ref " ++ name ++ "(fmn_ref xs, fmn_ref ys)") (appBody c)
    HShow t -> withProto ("static void " ++ name ++ "(fmn_sb *b, " ++ classType (clsOf info t) ++ " x)") (needClass info (clsOf info t) >> emit "(void)x;" >> showBody t)
    HShowTree e -> withProto ("static void " ++ name ++ "(fmn_sb *b, fmn_ref x, int *first)") (showTreeBody e)
    HPortEnc t -> withProto ("static fmn_ref " ++ name ++ "(" ++ classType (clsOf info t) ++ " x)") (needClass info (clsOf info t) >> emit "(void)x;" >> portEncBody info t)
    HPortDec t -> withProto ("static int " ++ name ++ "(fmn_ref j, " ++ classType (clsOf info t) ++ " *out)") (needClass info (clsOf info t) >> portDecBody info t)
    HPortDecW t ->
      withProto ("static int " ++ name ++ "(fmn_ref j, fmn_word *out)") $
        do  let c = clsOf info t
            needClass info c
            d <- helper (HPortDec t)
            emit (classType c ++ " v;")
            emit ("if (!" ++ d ++ "(j, &v)) return 0;")
            w <- adaptOwn c (abiClass c) "v"
            emit ("*out = " ++ wordMk c w ++ ";")
            emit "return 1;"
    HFromList c -> withProto ("static fmn_ref " ++ name ++ "(int64_t max, fmn_ref xs, fmn_ref *rest)") (fromListBody c)
    HVecFromList c st -> withProto ("static fmn_ref " ++ name ++ "(fmn_ref xs)") (vecFromListBody c st)
    HVecToList c st -> withProto ("static fmn_ref " ++ name ++ "(fmn_ref v)") (vecToListBody c st)
    HVecSortCmp c st -> withProto ("static int " ++ name ++ "(void *f, const void *pa, const void *pb)") (vecSortCmpBody c st)
    HVecCmp t -> withProto ("static int " ++ name ++ "(const void *pa, const void *pb)") (vecCmpBody t)
    HHash t -> withProto ("static uint64_t " ++ name ++ "(" ++ classType (clsOf info t) ++ " a)") (needClass info (clsOf info t) >> hashBody t)
    HJdEq t -> withProto ("static uint8_t " ++ name ++ "(fmn_ref a, fmn_ref b)") (needClass info (clsOf info t) >> jdEqBody info t)
    HArrAt -> withProto ("static fmn_word " ++ name ++ "(fmn_ref arr, int64_t i)") arrAtBody
  where
    withProto sig body =
      do  modify' (\g -> g { gProtos = (sig ++ ";") : gProtos g })
          emit (sig ++ " {")
          _ <- indented body
          emit "}"
          emit ""

    eqBody t =
      case t of
        TyTuple ts -> structEq t ts
        TyRecord fs -> structEq t (map snd fs)
        TyFun _ _ ->
          do  emit "if (a == b) return 1;"
              emit "fmn_panic_eq_fun();"
              emit "return 0;"
        -- a type variable that no use fixes (`[] == []`, `List.maximum []`): no value of this type can exist at run time
        TyCon "ref" [] -> emit "(void)a; (void)b;" >> emit "return 1;"
        TyCon "elm/core:List.List" [e] -> listEq e
        TyCon "elm/core:Elm.JsArray.JsArray" [e] -> jsArrayEq e
        TyCon n [e] | isVectorType info n -> vectorEq e
        -- T1a-2 (O7): a handle of Concurrent is one record per process or channel: equal records, equal ids
        TyCon n _ | isConcType info n -> emit "return a == b;"
        -- LAZY-1a: a cell is a closure in JavaScript, so `==` is the crash of `==` on functions after the identity test
        TyCon n _ | isLazyType info n ->
          do  emit "if (a == b) return 1;"
              emit "fmn_panic_eq_fun();"
              emit "return 0;"
        TyCon "elm/core:Dict.Dict" [kt, vt] -> dictEq kt vt
        -- the built-in types of elm/json and elm/bytes: structural equality in the runtime
        TyCon "elm/json:Json.Encode.Value" [] -> emit "return fmn_json_eq(a, b);"
        TyCon "elm/json:Json.Decode.Decoder" [_] -> emit "return fmn_jd_eq(a, b);"
        TyCon "elm/bytes:Bytes.Bytes" [] -> emit "return fmn_bytes_eq(a, b);"
        TyCon "elm/regex:Regex.Regex" [] -> emit "return fmn_re_eq(a, b);"
        TyCon "elm/file:File.File" [] -> emit "return fmn_file_eq(a, b);"     -- WEB-file: as Elm's _Utils_eqHelp on two File objects
        -- COMPAT-1: a Task is the marker type `Task` of Platform, not an enum: compared as Elm's _Utils_eqHelp compares the objects
        TyCon "elm/core:Platform.Task" [xt, vt] -> taskEq xt vt
        TyCon n args | Just ctors <- ctorsOf info n args, Map.member n (iUnions info) -> customEq n ctors
        _ -> failUnit ("equality at " ++ mtypeText t ++ " is not supported by the C generator yet") >> emit "return 0;"

    structEq t ts =
      do  let sc = clsOf info t
          forM_ (zip [0 :: Int ..] ts) $ \(i, ty) ->
            do  x <- structField info sc ty i "a"
                y <- structField info sc ty i "b"
                e <- eqExpr info ty x y
                emit ("if (!" ++ e ++ ") return 0;")
          emit "return 1;"

    -- V1: two Vectors are equal when they have the same length and equal elements
    vectorEq e =
      do  let ec = clsOf info e
          needClass info ec
          emit "int64_t i, n;"
          emit "if (a == b) return 1;"
          emit "n = FMN_VECTOR_LEN(a);"
          emit "if (n != FMN_VECTOR_LEN(b)) return 0;"
          emit "for (i = 0; i < n; i++) {"
          indented $
            do  emit (classType ec ++ " xe = " ++ vecRead info e "a" "i" ++ ";")
                emit (classType ec ++ " ye = " ++ vecRead info e "b" "i" ++ ";")
                en <- eqExpr info e "xe" "ye"
                emit ("if (!" ++ en ++ ") return 0;")
          emit "}"
          emit "return 1;"

    -- V1: the elements of a list, in order, as a new Vector (the list is borrowed: the elements get counts of their own)
    -- H21d: the comparison function f (a closure, borrowed) on two elements that stay in the vector: each is copied out, given its own counts
    -- (the closure consumes its arguments), put in the closure ABI (a struct is boxed) and f is applied; GT (2) means "a goes after b"
    vecSortCmpBody c st =
      do  let ty = classType c
              sty = VecStore.storeType st c
              load q = VecStore.fromStore st c ("*(const " ++ sty ++ " *)" ++ q)
          needClass info c
          rcMode <- gets gRc
          emit (ty ++ " x = " ++ load "pa" ++ ", y = " ++ load "pb" ++ ";")
          when rcMode (dupVars' c "x" >> dupVars' c "y")
          bx <- adaptOwn c (abiClass c) "x"
          by <- adaptOwn c (abiClass c) "y"
          emit ("return fmn_ap2((fmn_ref)f, " ++ (if abiClass c == CRef then "3u" else "0u") ++ ", " ++ wordMk c bx ++ ", " ++ wordMk c by ++ ")" ++ ".b == 2u;")

    -- H21: the sign of the comparison of two elements (addresses), the compare of `compare` at the exact element type
    vecCmpBody t =
      do  let ec = clsOf info t
              st = elemStore info t
              load q = VecStore.fromStore st ec ("*(const " ++ VecStore.storeType st ec ++ " *)" ++ q)
          needClass info ec
          emit (classType ec ++ " a = " ++ load "pa" ++ ", b = " ++ load "pb" ++ ";")
          c <- cmpExpr info t "a" "b"
          emit ("return " ++ c ++ ";")

    vecFromListBody c st =
      do  let fcs = [boxedClass c, CRef]
              ty = classType c
              sty = VecStore.storeType st c
              cell = "((" ++ objType fcs ++ " *)p)"
          needObj fcs
          needClass info c
          desc <- vecDesc info c
          rcMode <- gets gRc
          emit "int64_t n = 0, i;"
          emit "fmn_ref p = xs, r;"
          emit ("while (" ++ tagOf "p" ++ " != 0u) { n++; p = " ++ fl fcs 1 cell ++ "; }")
          emit ("r = fmn_vector_new(n, (uint32_t)sizeof(" ++ sty ++ "), " ++ desc ++ ");")
          emit "p = xs;"
          emit "for (i = 0; i < n; i++) {"
          indented $
            do  x <- readF fcs 0 cell c
                emit (ty ++ " el = " ++ x ++ ";")
                when rcMode (dupVars' c "el")
                emit ("FMN_VECTOR_AT(r, " ++ sty ++ ", i) = " ++ VecStore.toStore st "el" ++ ";")
                emit ("p = " ++ fl fcs 1 cell ++ ";")
          emit "}"
          emit "FMN_VECTOR_LEN(r) = n;"
          emit "return r;"

    -- V1: the elements of a (borrowed) Vector as a list
    vecToListBody c st =
      do  let bc = boxedClass c
              ty = classType c
              sty = VecStore.storeType st c
          needObj [bc, CRef]
          needClass info c
          rcMode <- gets gRc
          emit "int64_t i;"
          nil <- nullaryOwned 0
          emit ("fmn_ref r = " ++ nil ++ ";")
          emit "for (i = FMN_VECTOR_LEN(v) - 1; i >= 0; i--) {"
          indented $
            do  emit (ty ++ " el = " ++ VecStore.fromStore st c ("FMN_VECTOR_AT(v, " ++ sty ++ ", i)") ++ ";")
                when rcMode (dupVars' c "el")
                b <- adapt c bc "el"
                o <- allocObj [bc, CRef] 1 [b, "r"]
                emit ("r = " ++ o ++ ";")
          emit "}"
          emit "return r;"

    -- two JsArrays are equal when they have the same length and equal elements (Elm: `_Utils_eq` on JavaScript arrays)
    jsArrayEq e =
      do  let ec = clsOf info e
          needClass info ec
          emit "int64_t i, n;"
          emit "if (a == b) return 1;"
          emit "n = fmn_ja_length(a);"
          emit "if (n != fmn_ja_length(b)) return 0;"
          emit "for (i = 0; i < n; i++) {"
          indented $
            do  x <- adapt (boxedClass ec) ec ("fmn_ja_data(a)[i]" ++ wordSel ec)
                y <- adapt (boxedClass ec) ec ("fmn_ja_data(b)[i]" ++ wordSel ec)
                en <- eqExpr info e x y
                emit ("if (!" ++ en ++ ") return 0;")
          emit "}"
          emit "return 1;"

    listEq e =
      do  let ec = clsOf info e
          let fcs = [boxedClass ec, CRef]
          needObj fcs
          needClass info ec
          emit "for (;;) {"
          indented $
            do  emit "if (a == b) return 1;"
                emit ("if (" ++ tagOf "a" ++ " != " ++ tagOf "b" ++ ") return 0;")
                emit ("if (" ++ tagOf "a" ++ " == 0u) return 1;")
                emit (objType fcs ++ " *ca = (" ++ objType fcs ++ " *)a, *cb = (" ++ objType fcs ++ " *)b;")
                x <- readF fcs 0 "ca" ec
                y <- readF fcs 0 "cb" ec
                en <- eqExpr info e x y
                emit ("if (!" ++ en ++ ") return 0;")
                emit ("a = " ++ fl fcs 1 "ca" ++ "; b = " ++ fl fcs 1 "cb" ++ ";")
          emit "}"

    -- Elm compares two dictionaries as their association lists (`Dict.toList`), not as trees: the same entries in a
    -- differently shaped tree are equal. The tree is walked in order with an explicit stack (a node is
    -- RBNode_elm_builtin color key value left right, tag 0; the empty tree is tag 1).
    dictEq kt vt =
      do  let kc = clsOf info kt
          let vc = clsOf info vt
          let fcs = [CEnum, boxedClass kc, boxedClass vc, CRef, CRef]
          needObj fcs
          needClass info kc
          needClass info vc
          let cell = "(" ++ objType fcs ++ " *)"
          emit "if (a == b) return 1;"
          emit "fmn_ref sa[128], sb[128];"
          emit "int na = 0, nb = 0;"
          emit "for (;;) {"
          indented $
            do  emit ("while (" ++ tagOf "a" ++ " == 0u) { sa[na++] = a; a = " ++ fl fcs 3 ("(" ++ cell ++ "a)") ++ "; }")
                emit ("while (" ++ tagOf "b" ++ " == 0u) { sb[nb++] = b; b = " ++ fl fcs 3 ("(" ++ cell ++ "b)") ++ "; }")
                emit "if (na == 0 || nb == 0) return na == nb;"
                emit "a = sa[--na]; b = sb[--nb];"
                ka <- readF fcs 1 ("(" ++ cell ++ "a)") kc
                kb <- readF fcs 1 ("(" ++ cell ++ "b)") kc
                ek <- eqExpr info kt ka kb
                emit ("if (!" ++ ek ++ ") return 0;")
                va <- readF fcs 2 ("(" ++ cell ++ "a)") vc
                vb <- readF fcs 2 ("(" ++ cell ++ "b)") vc
                ev <- eqExpr info vt va vb
                emit ("if (!" ++ ev ++ ") return 0;")
                emit ("a = " ++ fl fcs 4 ("(" ++ cell ++ "a)") ++ "; b = " ++ fl fcs 4 ("(" ++ cell ++ "b)") ++ ";")
          emit "}"

    -- COMPAT-1: succeed and fail compare their values (Task.succeed 1 == Task.succeed 1 is True in Elm); the other task objects
    -- hold a callback, which Elm compares as a function: the crash of `==` on functions (the same object was equal above)
    taskEq xt vt =
      do  emit "if (a == b) return 1;"
          emit ("if (" ++ tagOf "a" ++ " != " ++ tagOf "b" ++ ") return 0;")
          emit ("switch (" ++ tagOf "a" ++ ") {")
          forM_ [("FMN_TAG_TASK_SUCCEED", vt), ("FMN_TAG_TASK_FAIL", xt)] $ \(tag, ty) ->
            do  let c = clsOf info ty
                needClass info c
                emit ("case " ++ tag ++ ": {")
                indented $
                  do  x <- adapt (abiClass c) c ("((fmn_task_val *)a)->v" ++ wordSel c)
                      y <- adapt (abiClass c) c ("((fmn_task_val *)b)->v" ++ wordSel c)
                      en <- eqExpr info ty x y
                      emit ("return " ++ en ++ ";")
                emit "}"
          emit "default: fmn_panic_eq_fun(); return 0;"
          emit "}"

    customEq n ctors
      | maybe False usEnum (Map.lookup n (iUnions info)) = emit "return a == b;"
      | otherwise =
          do  emit "if (a == b) return 1;"
              emit ("if (" ++ tagOf "a" ++ " != " ++ tagOf "b" ++ ") return 0;")
              emit ("switch (" ++ tagOf "a" ++ ") {")
              forM_ ctors $ \(_, tag, fs) ->
                when (not (null fs)) $
                  do  let fcs = map (boxedClass . clsOf info) fs
                      needObj fcs
                      emit ("case " ++ show tag ++ "u: {")
                      indented $
                        do  emit (objType fcs ++ " *ca = (" ++ objType fcs ++ " *)a, *cb = (" ++ objType fcs ++ " *)b;")
                            forM_ (zip3 [0 :: Int ..] fs fcs) $ \(i, ty, _) ->
                              do  needClass info (clsOf info ty)
                                  x <- readF fcs i "ca" (clsOf info ty)
                                  y <- readF fcs i "cb" (clsOf info ty)
                                  en <- eqExpr info ty x y
                                  emit ("if (!" ++ en ++ ") return 0;")
                            emit "return 1;"
                      emit "}"
              emit "default: return 1;"
              emit "}"

    cmpBody t =
      case t of
        TyTuple ts -> structCmp t ts
        -- (A4b) records: the fields in alphabetical order (the exact type keeps Elm's order of names, which is not)
        TyRecord fs -> structCmpAt t (alphabetical fs)
        TyCon "ref" [] -> emit "(void)a; (void)b;" >> emit "return 0;"
        TyCon "elm/core:List.List" [e] -> listCmp e
        TyCon "elm/core:Array.Array" [e] -> arrayCmp e
        TyCon n [e] | isVectorType info n -> vectorCmp e
        TyCon "elm/core:Dict.Dict" [kt, vt] -> dictCmp kt vt
        TyCon n args | structural "compare" t, Just ctors <- ctorsOf info n args -> customCmp n ctors
        _ -> failUnit ("comparison at " ++ Derived.mtypeSource t ++ " is not supported by the C generator") >> emit "return 0;"

    -- (A4b) the fields of a record type with their positions in the struct, by name (code point order)
    alphabetical fs =
      [ (i, ty) | (_, i, ty) <- List.sortOn (\(n, _, _) -> n) [ (n, i, ty) | (i, (n, ty)) <- zip [0 :: Int ..] fs ] ]

    -- (A4b) a custom type whose `compare`/`hash` the structural code generates: a derived one, or one of elm/core's
    -- (`Maybe`, `Result`, `Set` behind its constructor, `Order`)
    structural member t =
      case t of
        TyCon n _ -> Set.member (member, t) (iDerived info) || n `elem` structuralCore
        _ -> False

    structuralCore = [ "elm/core:Maybe.Maybe", "elm/core:Result.Result", "elm/core:Set.Set", "elm/core:Basics.Order" ]

    -- constructors by `Derived.ctorRank` (Nothing first), then the fields left to right
    customCmp n ctors
      | maybe False usEnum (Map.lookup n (iUnions info)) = emit "return fmn_i_cmp((int64_t)a, (int64_t)b);"
      | otherwise =
          do  let rank x = case Derived.ctorRank n 0 of { 0 -> tagOf x; _ -> "(1 - (int)" ++ tagOf x ++ ")" }
              emit ("if (" ++ tagOf "a" ++ " != " ++ tagOf "b" ++ ") return " ++ rank "a" ++ " < " ++ rank "b" ++ " ? -1 : 1;")
              emit ("switch (" ++ tagOf "a" ++ ") {")
              forM_ ctors $ \(_, tag, fs) ->
                when (not (null fs)) $
                  do  let fcs = map (boxedClass . clsOf info) fs
                      needObj fcs
                      emit ("case " ++ show tag ++ "u: {")
                      indented $
                        do  emit (objType fcs ++ " *ca = (" ++ objType fcs ++ " *)a, *cb = (" ++ objType fcs ++ " *)b;")
                            forM_ (zip [0 :: Int ..] fs) $ \(i, ty) ->
                              do  needClass info (clsOf info ty)
                                  x <- readF fcs i "ca" (clsOf info ty)
                                  y <- readF fcs i "cb" (clsOf info ty)
                                  c <- cmpExpr info ty x y
                                  emit ("{ int c = " ++ c ++ "; if (c != 0) return c; }")
                            emit "return 0;"
                      emit "}"
              emit "default: return 0;"
              emit "}"

    -- (A4b) an Array as its `toList`: element by element (Elm's `Array.get`), then the shorter first
    arrayCmp e =
      do  let ec = clsOf info e
              afcs = [CI64, CI64, CRef, CRef]
          needObj afcs
          needClass info ec
          at <- helper HArrAt
          emit ("int64_t i, la = " ++ fl afcs 0 ("((" ++ objType afcs ++ " *)a)") ++ ", lb = " ++ fl afcs 0 ("((" ++ objType afcs ++ " *)b)") ++ ";")
          emit "int64_t n = la < lb ? la : lb;"
          emit "for (i = 0; i < n; i++) {"
          indented $
            do  x <- adapt (boxedClass ec) ec (at ++ "(a, i)" ++ wordSel ec)
                emit (classType ec ++ " xe = " ++ x ++ ";")
                y <- adapt (boxedClass ec) ec (at ++ "(b, i)" ++ wordSel ec)
                emit (classType ec ++ " ye = " ++ y ++ ";")
                c <- cmpExpr info e "xe" "ye"
                emit ("{ int c = " ++ c ++ "; if (c != 0) return c; }")
          emit "}"
          emit "return la < lb ? -1 : la > lb ? 1 : 0;"

    -- (A4b) a Vector: element by element, then the shorter first
    vectorCmp e =
      do  let ec = clsOf info e
          needClass info ec
          emit "int64_t i, la = FMN_VECTOR_LEN(a), lb = FMN_VECTOR_LEN(b);"
          emit "int64_t n = la < lb ? la : lb;"
          emit "for (i = 0; i < n; i++) {"
          indented $
            do  emit (classType ec ++ " xe = " ++ vecRead info e "a" "i" ++ ";")
                emit (classType ec ++ " ye = " ++ vecRead info e "b" "i" ++ ";")
                c <- cmpExpr info e "xe" "ye"
                emit ("{ int c = " ++ c ++ "; if (c != 0) return c; }")
          emit "}"
          emit "return la < lb ? -1 : la > lb ? 1 : 0;"

    -- (A4b) a Dict as its ascending `toList`: the two trees walked in order together (as dictEq), key then value
    dictCmp kt vt =
      do  let kc = clsOf info kt
          let vc = clsOf info vt
          let fcs = [CEnum, boxedClass kc, boxedClass vc, CRef, CRef]
          needObj fcs
          needClass info kc
          needClass info vc
          let cell = "(" ++ objType fcs ++ " *)"
          emit "fmn_ref sa[128], sb[128];"
          emit "int na = 0, nb = 0;"
          emit "for (;;) {"
          indented $
            do  emit ("while (" ++ tagOf "a" ++ " == 0u) { sa[na++] = a; a = " ++ fl fcs 3 ("(" ++ cell ++ "a)") ++ "; }")
                emit ("while (" ++ tagOf "b" ++ " == 0u) { sb[nb++] = b; b = " ++ fl fcs 3 ("(" ++ cell ++ "b)") ++ "; }")
                emit "if (na == 0 || nb == 0) return na == nb ? 0 : na == 0 ? -1 : 1;"
                emit "a = sa[--na]; b = sb[--nb];"
                ka <- readF fcs 1 ("(" ++ cell ++ "a)") kc
                kb <- readF fcs 1 ("(" ++ cell ++ "b)") kc
                ck <- cmpExpr info kt ka kb
                emit ("{ int c = " ++ ck ++ "; if (c != 0) return c; }")
                va <- readF fcs 2 ("(" ++ cell ++ "a)") vc
                vb <- readF fcs 2 ("(" ++ cell ++ "b)") vc
                cv <- cmpExpr info vt va vb
                emit ("{ int c = " ++ cv ++ "; if (c != 0) return c; }")
                emit ("a = " ++ fl fcs 4 ("(" ++ cell ++ "a)") ++ "; b = " ++ fl fcs 4 ("(" ++ cell ++ "b)") ++ ";")
          emit "}"

    -- (A4b) Elm's `Array.get` without the bounds check (elm/core Array: length, startShift, tree, tail; a node is SubTree 0 or Leaf 1)
    arrAtBody =
      do  let afcs = [CI64, CI64, CRef, CRef]
              cell = "((" ++ objType afcs ++ " *)arr)"
              node x = fl [CRef] 0 ("((" ++ objType [CRef] ++ " *)" ++ x ++ ")")
          needObj afcs
          needObj [CRef]
          emit ("int64_t len = " ++ fl afcs 0 cell ++ ", s = " ++ fl afcs 1 cell ++ ";")
          emit "fmn_ref t;"
          emit ("if (i >= (int64_t)(((uint64_t)len >> 5) << 5)) return fmn_ja_data(" ++ fl afcs 3 cell ++ ")[i & 31];")
          emit ("t = " ++ fl afcs 2 cell ++ ";")
          emit "for (;;) {"
          emit "  fmn_ref nd = fmn_ja_data(t)[(i >> s) & 31].p;"
          emit ("  if (" ++ tagOf "nd" ++ " == 1u) return fmn_ja_data(" ++ node "nd" ++ ")[i & 31];")
          emit ("  t = " ++ node "nd" ++ ";")
          emit "  s -= 5;"
          emit "}"

    -- (A4b) the structural hash: `fmn_hash_combine` over the parts in the order of `compare` (constructors by their rank first)
    hashBody t =
      case t of
        TyTuple ts -> structHash t ts
        TyRecord fs -> structHashAt t (alphabetical fs)
        TyCon "ref" [] -> emit "(void)a;" >> emit "return 0u;"
        TyCon "elm/core:List.List" [e] ->
          do  let ec = clsOf info e
              let fcs = [boxedClass ec, CRef]
              needObj fcs
              needClass info ec
              emit "uint64_t h = 0x4C6973744C697374ULL;"
              emit ("while (" ++ tagOf "a" ++ " != 0u) {")
              indented $
                do  emit (objType fcs ++ " *ca = (" ++ objType fcs ++ " *)a;")
                    x <- readF fcs 0 "ca" ec
                    hx <- hashExpr info e x
                    emit ("h = fmn_hash_combine(h, " ++ hx ++ ");")
                    emit ("a = " ++ fl fcs 1 "ca" ++ ";")
              emit "}"
              emit "return h;"
        TyCon "elm/core:Array.Array" [e] ->
          do  let ec = clsOf info e
              let afcs = [CI64, CI64, CRef, CRef]
              needObj afcs
              needClass info ec
              at <- helper HArrAt
              emit ("int64_t i, n = " ++ fl afcs 0 ("((" ++ objType afcs ++ " *)a)") ++ ";")
              emit "uint64_t h = 0x4C6973744C697374ULL;"
              emit "for (i = 0; i < n; i++) {"
              indented $
                do  x <- adapt (boxedClass ec) ec (at ++ "(a, i)" ++ wordSel ec)
                    emit (classType ec ++ " xe = " ++ x ++ ";")
                    hx <- hashExpr info e "xe"
                    emit ("h = fmn_hash_combine(h, " ++ hx ++ ");")
              emit "}"
              emit "return h;"
        TyCon n [e] | isVectorType info n ->
          do  let ec = clsOf info e
              needClass info ec
              emit "int64_t i, n = FMN_VECTOR_LEN(a);"
              emit "uint64_t h = 0x4C6973744C697374ULL;"
              emit "for (i = 0; i < n; i++) {"
              indented $
                do  emit (classType ec ++ " xe = " ++ vecRead info e "a" "i" ++ ";")
                    hx <- hashExpr info e "xe"
                    emit ("h = fmn_hash_combine(h, " ++ hx ++ ");")
              emit "}"
              emit "return h;"
        TyCon "elm/core:Dict.Dict" [kt, vt] ->
          do  let kc = clsOf info kt
              let vc = clsOf info vt
              let fcs = [CEnum, boxedClass kc, boxedClass vc, CRef, CRef]
              needObj fcs
              needClass info kc
              needClass info vc
              let cell = "(" ++ objType fcs ++ " *)"
              emit "uint64_t h = 0x44696374ULL;"
              emit "fmn_ref st[128];"
              emit "int n = 0;"
              emit "for (;;) {"
              indented $
                do  emit ("while (" ++ tagOf "a" ++ " == 0u) { st[n++] = a; a = " ++ fl fcs 3 ("(" ++ cell ++ "a)") ++ "; }")
                    emit "if (n == 0) return h;"
                    emit "a = st[--n];"
                    kx <- readF fcs 1 ("(" ++ cell ++ "a)") kc
                    hk <- hashExpr info kt kx
                    emit ("h = fmn_hash_combine(h, " ++ hk ++ ");")
                    v <- readF fcs 2 ("(" ++ cell ++ "a)") vc
                    hv <- hashExpr info vt v
                    emit ("h = fmn_hash_combine(h, " ++ hv ++ ");")
                    emit ("a = " ++ fl fcs 4 ("(" ++ cell ++ "a)") ++ ";")
              emit "}"
        TyCon n args | structural "hash" t, Just ctors <- ctorsOf info n args -> customHash n ctors
        _ -> failUnit ("hash at " ++ Derived.mtypeSource t ++ " is not supported by the C generator") >> emit "return 0u;"

    structHash t ts = structHashAt t (zip [0 :: Int ..] ts)

    structHashAt t its =
      do  let sc = clsOf info t
          emit ("uint64_t h = " ++ show (length its) ++ "u;")
          forM_ its $ \(i, ty) ->
            do  x <- structField info sc ty i "a"
                hx <- hashExpr info ty x
                emit ("h = fmn_hash_combine(h, " ++ hx ++ ");")
          emit "return h;"

    customHash n ctors
      | maybe False usEnum (Map.lookup n (iUnions info)) = emit "return fmn_hash_mix((uint64_t)a);"
      | otherwise =
          do  let rank = case Derived.ctorRank n 0 of { 0 -> tagOf "a"; _ -> "(1 - (int)" ++ tagOf "a" ++ ")" }
              emit ("uint64_t h = fmn_hash_mix((uint64_t)" ++ rank ++ ");")
              emit ("switch (" ++ tagOf "a" ++ ") {")
              forM_ ctors $ \(_, tag, fs) ->
                when (not (null fs)) $
                  do  let fcs = map (boxedClass . clsOf info) fs
                      needObj fcs
                      emit ("case " ++ show tag ++ "u: {")
                      indented $
                        do  emit (objType fcs ++ " *ca = (" ++ objType fcs ++ " *)a;")
                            forM_ (zip [0 :: Int ..] fs) $ \(i, ty) ->
                              do  needClass info (clsOf info ty)
                                  x <- readF fcs i "ca" (clsOf info ty)
                                  hx <- hashExpr info ty x
                                  emit ("h = fmn_hash_combine(h, " ++ hx ++ ");")
                            emit "return h;"
                      emit "}"
              emit "default: return h;"
              emit "}"

    structCmp t ts = structCmpAt t (zip [0 :: Int ..] ts)

    -- the fields by their position in the struct, in the order of the comparison
    structCmpAt t its =
      do  let sc = clsOf info t
          forM_ its $ \(i, ty) ->
            do  x <- structField info sc ty i "a"
                y <- structField info sc ty i "b"
                c <- cmpExpr info ty x y
                emit ("{ int c = " ++ c ++ "; if (c != 0) return c; }")
          emit "return 0;"

    listCmp e =
      do  let ec = clsOf info e
          let fcs = [boxedClass ec, CRef]
          needObj fcs
          needClass info ec
          emit "for (;;) {"
          indented $
            do  emit ("if (" ++ tagOf "a" ++ " == 0u) return " ++ tagOf "b" ++ " == 0u ? 0 : -1;")
                emit ("if (" ++ tagOf "b" ++ " == 0u) return 1;")
                emit (objType fcs ++ " *ca = (" ++ objType fcs ++ " *)a, *cb = (" ++ objType fcs ++ " *)b;")
                x <- readF fcs 0 "ca" ec
                y <- readF fcs 0 "cb" ec
                c <- cmpExpr info e x y
                emit ("{ int c = " ++ c ++ "; if (c != 0) return c; }")
                emit ("a = " ++ fl fcs 1 "ca" ++ "; b = " ++ fl fcs 1 "cb" ++ ";")
          emit "}"

    -- Debug.toString at an exact type: Elm's format (decisions L16, L29)
    showBody t =
      case t of
        TyTuple ts ->
          do  emit "fmn_sb_puts(b, \"(\");"
              forM_ (zip [0 :: Int ..] ts) $ \(i, ty) ->
                do  when (i > 0) (emit "fmn_sb_puts(b, \",\");")
                    v <- structField info (clsOf info t) ty i "x"
                    showStmt info ty "b" v
              emit "fmn_sb_puts(b, \")\");"
        TyRecord [] -> emit "fmn_sb_puts(b, \"{}\");"          -- Elm prints the empty record as {}
        TyRecord fs ->
          do  emit "fmn_sb_puts(b, \"{ \");"
              forM_ (zip [0 :: Int ..] fs) $ \(i, (n, ty)) ->
                do  emit ("fmn_sb_puts(b, \"" ++ (if i > 0 then ", " else "") ++ n ++ " = \");")
                    v <- structField info (clsOf info t) ty i "x"
                    showStmt info ty "b" v
              emit "fmn_sb_puts(b, \" }\");"
        TyCon "elm/core:List.List" [e] ->
          do  let ec = clsOf info e
              let fcs = [boxedClass ec, CRef]
              needObj fcs
              needClass info ec
              emit "int first = 1;"
              emit "fmn_sb_puts(b, \"[\");"
              emit ("while (" ++ tagOf "x" ++ " != 0u) {")
              indented $
                do  emit (objType fcs ++ " *c = (" ++ objType fcs ++ " *)x;")
                    emit "if (!first) fmn_sb_puts(b, \",\");"
                    emit "first = 0;"
                    v <- readF fcs 0 "c" ec
                    showStmt info e "b" v
                    emit ("x = " ++ fl fcs 1 "c" ++ ";")
              emit "}"
              emit "fmn_sb_puts(b, \"]\");"
        TyCon "elm/core:Dict.Dict" [kt, vt] ->
          do  emit "fmn_sb_puts(b, \"Dict.fromList [\");"
              dictWalk kt vt "x" (\kk vv -> do { emit "fmn_sb_puts(b, \"(\");"; showStmt info kt "b" kk; emit "fmn_sb_puts(b, \",\");"; showStmt info vt "b" vv; emit "fmn_sb_puts(b, \")\");" })
              emit "fmn_sb_puts(b, \"]\");"
        TyCon "elm/core:Set.Set" [e] ->
          do  -- ERASE-1: an erased Set is its Dict
              let erased = Erase.isErased (iUnions info) "elm/core:Set.Set"
              when (not erased) (needObj [CRef])
              emit "fmn_sb_puts(b, \"Set.fromList [\");"
              dictWalk e TyUnit (if erased then "x" else fl [CRef] 0 ("((" ++ objType [CRef] ++ " *)x)")) (\kk _ -> showStmt info e "b" kk)
              emit "fmn_sb_puts(b, \"]\");"
        TyCon "elm/core:Array.Array" [e] ->
          do  let ec = clsOf info e
              let afcs = [CI64, CI64, CRef, CRef]
              needObj afcs
              needClass info ec
              th <- helper (HShowTree e)
              emit "int first = 1;"
              emit (objType afcs ++ " *a = (" ++ objType afcs ++ " *)x;")
              emit "fmn_sb_puts(b, \"Array.fromList [\");"
              emit ("{ int64_t j, m = fmn_ja_length(" ++ fl afcs 2 "a" ++ "); for (j = 0; j < m; j++) " ++ th ++ "(b, fmn_ja_data(" ++ fl afcs 2 "a" ++ ")[j].p, &first); }")
              emit ("{ int64_t i, n = fmn_ja_length(" ++ fl afcs 3 "a" ++ ");")
              emit "  for (i = 0; i < n; i++) {"
              emit "    if (!first) fmn_sb_puts(b, \",\");"
              emit "    first = 0;"
              v <- adapt (boxedClass ec) ec ("fmn_ja_data(" ++ fl afcs 3 "a" ++ ")[i]" ++ wordSel ec)
              indented (indented (showStmt info e "b" v))
              emit "  } }"
              emit "fmn_sb_puts(b, \"]\");"
        -- V1: a Vector prints as `Vector.fromList [..]` (as Elm prints an Array)
        TyCon n [e] | isVectorType info n ->
          do  let ec = clsOf info e
              needClass info ec
              emit "int64_t i, n = FMN_VECTOR_LEN(x);"
              emit "fmn_sb_puts(b, \"Vector.fromList [\");"
              emit "for (i = 0; i < n; i++) {"
              indented $
                do  emit "if (i > 0) fmn_sb_puts(b, \",\");"
                    emit (classType ec ++ " el" ++ unusedOk ec ++ " = " ++ vecRead info e "x" "i" ++ ";")
                    showStmt info e "b" "el"
              emit "}"
              emit "fmn_sb_puts(b, \"]\");"
        -- ERASE-1: the value is the field; the constructor's name comes from the type
        _ | Just (c, f) <- Erase.erasedField (iUnions info) t ->
          do  emit ("fmn_sb_puts(b, \"" ++ c ++ " \");")
              emit "{ int64_t s0 = b->n;"
              indented (showStmt info f "b" "x")
              emit "  fmn_sb_wrap_arg(b, s0); }"
        TyCon n args | Just ctors <- ctorsOf info n args, Map.member n (iUnions info) -> customShow n ctors
        _ -> emit "fmn_sb_puts(b, \"{}\");"          -- an opaque value (Regex): Elm prints {} (decision L29)

    -- the entries of a Dict in order (an explicit stack): `entry` prints one (key, value)
    dictWalk kt vt root entry =
      do  let kc = clsOf info kt
          let vc = clsOf info vt
          let fcs = [CEnum, boxedClass kc, boxedClass vc, CRef, CRef]
          needObj fcs
          needClass info kc
          needClass info vc
          let cell = "(" ++ objType fcs ++ " *)"
          emit "{ fmn_ref st[128], t = (fmn_ref)(" >> return ()
          emit ("  " ++ root ++ ");")
          emit "  int n = 0, dfirst = 1;"
          emit "  for (;;) {"
          emit ("    while (" ++ tagOf "t" ++ " == 0u) { st[n++] = t; t = " ++ fl fcs 3 ("(" ++ cell ++ "t)") ++ "; }")
          emit "    if (n == 0) break;"
          emit "    t = st[--n];"
          emit "    if (!dfirst) fmn_sb_puts(b, \",\");"
          emit "    dfirst = 0;"
          kx <- readF fcs 1 ("(" ++ cell ++ "t)") kc
          vx <- readF fcs 2 ("(" ++ cell ++ "t)") vc
          _ <- indented (indented (entry kx vx))
          emit ("    t = " ++ fl fcs 4 ("(" ++ cell ++ "t)") ++ ";")
          emit "  } }"

    showTreeBody e =
      do  let ec = clsOf info e
          needObj [CRef]
          needClass info ec
          self <- gets (\g -> Map.findWithDefault "" (HShowTree e) (gHelpers g))
          emit "int64_t i, n;"
          emit ("fmn_ref arr = " ++ fl [CRef] 0 ("((" ++ objType [CRef] ++ " *)x)") ++ ";")
          emit "n = fmn_ja_length(arr);"
          emit ("if (" ++ tagOf "x" ++ " == 1u) {")
          indented $
            do  emit "for (i = 0; i < n; i++) {"
                emit "  if (!*first) fmn_sb_puts(b, \",\");"
                emit "  *first = 0;"
                v <- adapt (boxedClass ec) ec ("fmn_ja_data(arr)[i]" ++ wordSel ec)
                indented (showStmt info e "b" v)
                emit "}"
          emit "} else {"
          indented (emit ("for (i = 0; i < n; i++) " ++ self ++ "(b, fmn_ja_data(arr)[i].p, first);"))
          emit "}"

    customShow n ctors
      | maybe False usEnum (Map.lookup n (iUnions info)) =
          do  emit "switch (x) {"
              forM_ ctors $ \(c, tag, _) -> emit ("case " ++ show tag ++ ": fmn_sb_puts(b, \"" ++ c ++ "\"); break;")
              emit "default: break;"
              emit "}"
      | otherwise =
          do  emit ("switch (" ++ tagOf "x" ++ ") {")
              forM_ ctors $ \(c, tag, fs) ->
                do  emit ("case " ++ show tag ++ "u: {")
                    indented $
                      do  emit ("fmn_sb_puts(b, \"" ++ c ++ "\");")
                          when (not (null fs)) $
                            do  let fcs = map (boxedClass . clsOf info) fs
                                needObj fcs
                                emit (objType fcs ++ " *o = (" ++ objType fcs ++ " *)x;")
                                -- (A4c) a constructor whose fields all print without being read (`Ok ()`): no unused `o`
                                when (all (\ty -> case ty of { TyUnit -> True; TyFun _ _ -> True; _ -> False }) fs) (emit "(void)o;")
                                forM_ (zip3 [0 :: Int ..] fs fcs) $ \(i, ty, _) ->
                                  do  needClass info (clsOf info ty)
                                      emit "{ int64_t s0;"
                                      emit "  fmn_sb_puts(b, \" \");"
                                      emit "  s0 = b->n;"
                                      v <- readF fcs i "o" (clsOf info ty)
                                      indented (showStmt info ty "b" v)
                                      emit "  fmn_sb_wrap_arg(b, s0); }"
                          emit "break;"
                    emit "}"
              emit "default: break;"
              emit "}"

    -- List.take-like copy of the first `max` elements of a list into a JsArray; the rest of the list is stored in *rest
    fromListBody c =
      do  let fcs = [c, CRef]
          needObj fcs
          emit "int64_t n = 0, i;"
          emit "fmn_ref p = xs, r;"
          emit ("while (n < max && " ++ tagOf "p" ++ " != 0u) { n++; p = " ++ fl fcs 1 ("((" ++ objType fcs ++ " *)p)") ++ "; }")
          emit ("r = fmn_ja_new(n, " ++ vecTag c ++ ");")
          emit "p = xs;"
          emit "for (i = 0; i < n; i++) {"
          indented $
            do  emit ("fmn_ja_data(r)[i] = " ++ wordMk c (fl fcs 0 ("((" ++ objType fcs ++ " *)p)")) ++ ";")
                rcMode <- gets gRc
                when (rcMode && c == CRef) (emit ("fmn_dup(" ++ fl fcs 0 ("((" ++ objType fcs ++ " *)p)") ++ ");"))
                emit ("p = " ++ fl fcs 1 ("((" ++ objType fcs ++ " *)p)") ++ ";")
          emit "}"
          emit "*rest = p;"
          emit "return r;"

    appBody c =
      do  let fcs = [c, CRef]
          needObj fcs
          emit "fmn_ref res = ys;"
          emit "fmn_ref *link = &res;"
          emit ("while (" ++ tagOf "xs" ++ " != 0u) {")
          indented $
            do  emit (objType fcs ++ " *c = (" ++ objType fcs ++ " *)xs;")
                ms <- sitePre "list cell (append helper)"
                emit (objType fcs ++ " *n = (" ++ objType fcs ++ " *)fmn_alloc(sizeof(" ++ objType fcs ++ "), 1u, " ++ show (headRefsOf fcs) ++ ");")
                sitePost ms "n"
                mapM_ emit (spillStores fcs "n")
                mapM_ emit (fieldStores fcs 0 "n" (fl fcs 0 "c"))
                rcMode <- gets gRc
                when (rcMode && c == CRef) (emit ("fmn_dup(" ++ fl fcs 0 "c" ++ ");"))
                emit ("n->" ++ memberOf fcs 1 ++ " = ys;")
                emit ("*link = &n->h; link = &n->" ++ memberOf fcs 1 ++ "; xs = " ++ fl fcs 1 "c" ++ ";")
          emit "}"
          emit "return res;"
