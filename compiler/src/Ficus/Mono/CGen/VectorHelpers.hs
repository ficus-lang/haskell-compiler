{-# OPTIONS_GHC -Wall #-}
{-# LANGUAGE PatternGuards #-}
module Ficus.Mono.CGen.VectorHelpers
  ( vecTag
  , UpdateCheck(..)
  , updateCheck
  , checkedUpdate
  , vecElem
  , vecStore
  , elemStore
  , vecRead
  , vecStoreType
  , vecHasRefs
  , vecDesc
  , vecDescDef
  , sortMode
  , kernelValue
  )
  where


-- Ficus.Mono.CGen: the support of the JsArray and Vector kernels: element layout and storage, the checked update, sort modes, kernel values.


import Control.Monad.State.Strict (gets, modify')
import qualified Data.List as List
import qualified Data.Set as Set
import qualified Data.Map.Strict as Map
import qualified Ficus.Mono.HoistCheck as HoistCheck
import qualified Ficus.Mono.ExternAsync as ExternAsync
import qualified Ficus.Mono.ExternTask as ExternTask
import qualified Ficus.Mono.VecStore as VecStore
import Ficus.Mono.VecStore (Store(..))
import Ficus.Mono.Effects (noStepper)
import Ficus.Mono.Class
import Ficus.Mono.Ir
import Ficus.Mono.Layout

import Ficus.Mono.CGen.Base (G(..), CG, Info(..), emit, failWith, fresh, HKey(..), helper, needClass, clsOf)
import Ficus.Mono.CGen.CText (boxedClass, literal)
import Ficus.Mono.CGen.Values (variable)



-- KERNEL FUNCTIONS


-- the tag of a JsArray (a vector of words) by the class of its elements
vecTag :: Class -> String
vecTag c = if boxedClass c == CRef then "FIC_TAG_VEC_REF" else "FIC_TAG_VEC_RAW"


-- THE CHECKED UPDATE (S6, docs/STAGE4-S6.md). `JsArray.unsafeSet i x a` of a counted program consumes the array. The test and the write
-- are INLINE in the generated code: when the array is unique (count 1) and the index is in range the element is written in place (the
-- element that was there loses its count); otherwise the slow path `fic_ja_set` is called, which copies a shared array.
--
-- `UpdateCheck` is the place where the two elisions of the test go (HOIST-1, Ficus.Mono.Hoist; verified by Ficus.Mono.HoistCheck):
--   (i)  the vector is FRESH: created in this function and never shared before the update;
--   (ii) the update is in a self tail loop whose owned vector is tested once at entry, or in a unique clone such a loop calls.
-- Only Vector updates are elided; an Array update always tests the count.
data UpdateCheck
  = CheckCount        -- test the count at run time
  | KnownUnique       -- the compiler knows that the array is unique: no test of the count (the index is still tested)


-- | how the update of this vector expression is checked: no test when the checker's `uniqueExpr` holds for it (`names`: the claimed
-- locals of the clone being generated)
updateCheck :: Map.Map CloneId UniqueClaim -> Set.Set String -> MExpr -> UpdateCheck
updateCheck claims names v = if HoistCheck.uniqueExpr claims names v then KnownUnique else CheckCount


-- | the statements of a checked update; the result is the variable that holds the updated array
checkedUpdate :: UpdateCheck -> Class -> String -> String -> String -> CG String
checkedUpdate check c i x a =
  do  t <- fresh "upd"
      k <- fresh "ix"
      emit ("fic_ref " ++ t ++ " = " ++ a ++ ";")
      emit ("int64_t " ++ k ++ " = " ++ i ++ ";")
      let slot = "FIC_JA_DATA(" ++ t ++ ")[" ++ k ++ "]"
          write =
            if boxedClass c == CRef
              then "fic_ref old_" ++ t ++ " = " ++ slot ++ ".p; " ++ slot ++ " = " ++ x ++ "; fic_drop(old_" ++ t ++ ");"
              else slot ++ " = " ++ x ++ ";"
          test = case check of
                   CheckCount -> "FIC_JA_UNIQUE_AT(" ++ t ++ ", " ++ k ++ ")"
                   KnownUnique -> "FIC_JA_IN_RANGE(FIC_CHECK_UNIQUE(" ++ t ++ "), " ++ k ++ ")"
      emit ("if (" ++ test ++ ") { " ++ write ++ " FIC_STAT(fic_n_inplace++); }")
      emit ("else " ++ t ++ " = fic_ja_set(" ++ k ++ ", " ++ x ++ ", " ++ t ++ ");")
      return t


-- THE FLAT VECTOR (V1, docs/STAGE4-V1.md; runtime/fic_vector.h). The intrinsics are specialized by the layout of the element: the
-- key of each is the exact element type, its class `c` gives the C type `T` of an element (a scalar, `fic_ref`, or the struct of a
-- record or tuple), the element size `sizeof(T)` and the descriptor (NULL: no references; `fic_vd_ref`: one reference; a static
-- `fic_vd_<struct>` with the offsets of the reference fields: the pointer map).
--   read      `T g = FIC_VECTOR_GET(v, T, i);`                       inline (the bounds test is the Elm code of `Vector.get`)
--   update    `if (FIC_VECTOR_UNIQUE_AT(v, i)) { write } else v = fic_vector_set(i, &x, v, where);`   the checked update (as S6)
--   swap, push: the same shape; slice, append, fromList, toList: calls
-- `UpdateCheck` (above) is shared with the arrays: `KnownUnique` drops the test of the count from each fast path, so the two planned
-- elisions (fresh value, loop invariant) need no change here or in the runtime. Without counts (`--no-rc`) every update is the call,
-- which copies. `where` is the name of the function, for the FIC_WARN_COPY line.


-- | the element class of a Vector intrinsic
vecElem :: Info -> Key -> Class
vecElem info key =
  case key of
    Key [ByType m] -> clsOf info m
    Key [ByClass c] -> c
    _ -> CRef


-- | G30: the element storage of a Vector of this key (a sized element type at its natural width)
vecStore :: Info -> Key -> Store
vecStore info key =
  case key of
    Key [ByType m] -> VecStore.storeOf (iUnions info) m
    _ -> Slot


-- | G30: the storage of a Vector of elements of this exact type
elemStore :: Info -> MType -> Store
elemStore info = VecStore.storeOf (iUnions info)


-- | G30: element i of the Vector v (C texts) whose elements have the exact type e, as a value of e's class
vecRead :: Info -> MType -> String -> String -> String
vecRead info e v i =
  let c = clsOf info e
      st = elemStore info e
  in VecStore.fromStore st c ("FIC_VECTOR_AT(" ++ v ++ ", " ++ VecStore.storeType st c ++ ", " ++ i ++ ")")


-- | G30: the C type of a stored element of a Vector of elements of the exact type e
vecStoreType :: Info -> MType -> String
vecStoreType info e = VecStore.storeType (elemStore info e) (clsOf info e)


vecHasRefs :: Class -> Bool
vecHasRefs c = CRef `elem` leavesOf c


-- | the descriptor of a vector with elements of this class (a C expression)
vecDesc :: Info -> Class -> CG String
vecDesc info c =
  do  needClass info c
      case c of
        CRef -> return "&fic_vd_ref"
        CStruct fs | vecHasRefs c ->
          do  modify' (\g -> g { gVecDescs = Set.insert fs (gVecDescs g) })
              return ("&fic_vd_" ++ concatMap classTag fs)
        _ -> return "NULL"


-- the static descriptor of a struct class: the offsets of its reference fields (the fields of a struct are scalars and references)
vecDescDef :: [Class] -> [String]
vecDescDef fs =
  let tag = concatMap classTag fs
      ty = classType (CStruct fs)
      offs = [ "(uint16_t)offsetof(" ++ ty ++ ", f" ++ show i ++ ")" | (i, CRef) <- zip [0 :: Int ..] fs ]
  in [ "static const uint16_t fic_vo_" ++ tag ++ "[" ++ show (length offs) ++ "] = { " ++ List.intercalate ", " offs ++ " };"
     , "static const fic_vdesc fic_vd_" ++ tag ++ " = { " ++ show (length offs) ++ "u, fic_vo_" ++ tag ++ " };" ]


-- | H21: the comparison mode of a sort of vectors of the exact element type of the key: (mode, comparator expression)
sortMode :: Key -> CG (String, String)
sortMode key =
  case key of
    Key [ByType t] ->
      case t of
        TyCon "elm/core:Basics.Int" [] -> return ("FIC_SORT_I64", "NULL")
        TyCon "elm/core:Basics.Float" [] -> return ("FIC_SORT_F64", "NULL")
        TyCon "elm/core:Char.Char" [] -> return ("FIC_SORT_U32", "NULL")
        _ -> do { h <- helper (HVecCmp t); return ("FIC_SORT_CMP", h) }
    _ -> failWith "a Vector sort whose element type is not exact" >> return ("FIC_SORT_CMP", "NULL")


kernelValue :: Info -> String -> Key -> CG String
kernelValue info name key =
  case name of
    "elm/core:Vector.empty" ->
      do  let c = vecElem info key
          desc <- vecDesc info c
          -- a fresh object, so it is bound: callers may mention an atom more than once (Debug.log shows it and returns it)
          variable CRef ("fic_vector_new(0, (uint32_t)sizeof(" ++ VecStore.storeType (vecStore info key) c ++ "), " ++ desc ++ ")")
    "elm/core:Elm.JsArray.empty" | Key [ByClass c] <- key -> return ("fic_ja_empty(" ++ vecTag c ++ ")")
    "elm/core:Basics.e" -> return "2.718281828459045"
    "elm/core:Basics.pi" -> return "3.141592653589793"
    -- E1: the static empty bag (runtime/fic_platform.h); 0 of the unit class with FICUS_NO_STEPPER=1 (before E1)
    "elm/core:Platform.Cmd.none" -> bagNone
    "elm/core:Platform.Sub.none" -> bagNone
    -- elm/json: the primitive decoders are static objects (an owned reference to one), `null` is a static value
    "elm/json:Json.Decode.string" -> return "fic_jd_prim(FIC_JD_STRING)"
    "elm/json:Json.Decode.bool" -> return "fic_jd_prim(FIC_JD_BOOL)"
    "elm/json:Json.Decode.int" -> return "fic_jd_prim(FIC_JD_INT)"
    "elm/json:Json.Decode.float" -> return "fic_jd_prim(FIC_JD_FLOAT)"
    "elm/json:Json.Decode.value" -> return "fic_jd_prim(FIC_JD_VALUE)"
    "author/project:FicOverlayJson.objectKeys" -> return "fic_jd_prim(FIC_JD_KEYS)"
    "elm/json:Json.Encode.null" -> return "fic_json_null()"
    "elm/core:Browser.doc" -> literal CRef (LString "d")          -- DOM-d: the targets of Elm.Kernel.Browser.on (runtime/fic_browser.h)
    "elm/core:Browser.window" -> literal CRef (LString "w")
    -- FFI-e1: an extern task without arguments: a fresh task (owned), bound as Vector.empty is
    _ | Just (0, sym) <- ExternTask.parseCalleeId name, Key [ByType ft] <- key ->
      case ExternTask.signature ("the extern task of C symbol `" ++ ExternAsync.cSymbol sym ++ "`") ft of
        Left why -> failWith why
        Right sg ->
          do  mtOn <- gets gMt
              let taskHelper = (if ExternAsync.isAsyncSym sym then ExternAsync.helperText else ExternTask.helperText mtOn) sym sg     -- FFI-e2
              modify' (\g -> g { gProtos = if taskHelper `elem` gProtos g then gProtos g else taskHelper : gProtos g })
              variable CRef ((if ExternAsync.isAsyncSym sym then ExternAsync.callText else ExternTask.callText) sym sg [])
    _ -> failWith ("kernel value `" ++ name ++ "` is not supported by the C generator yet")
  where
    -- inline, like fic_jd_prim (not bound: a temporary would renumber every later one): a caller that mentions an atom twice only
    -- adds counts to an immortal object
    bagNone = return (if noStepper then "0" else "fic_bag_none_ref()")
