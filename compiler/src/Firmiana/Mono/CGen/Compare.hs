{-# OPTIONS_GHC -Wall #-}
{-# LANGUAGE PatternGuards #-}
module Firmiana.Mono.CGen.Compare
  ( eqExpr
  , cmpExpr
  , hashExpr
  )
  where


-- Firmiana.Mono.CGen: `==`, `compare` and `hash` at exact types.


import Control.Monad (forM)
import Control.Monad.State.Strict (gets)
import qualified Data.List as List
import qualified Data.Map.Strict as Map
import qualified Data.Set as Set
import Firmiana.Mono.Class
import Firmiana.Mono.Ir
import Firmiana.Mono.Layout
import qualified Firmiana.Mono.Sized as Sized
import qualified Firmiana.Mono.Derived as Derived
import qualified Firmiana.Mono.Erase as Erase

import Firmiana.Mono.CGen.Base (G(..), CG, Info(..), emit, failWith, fresh, isFunction, HKey(..), helper, clsOf, isStringT)
import Firmiana.Mono.CGen.CText (functionName)
import Firmiana.Mono.CGen.Values (dupVars')



-- an expression for `a == b` at an exact type (a and b are atoms)
eqExpr :: Info -> MType -> String -> String -> CG String
eqExpr info t a b
  | Just c <- Map.lookup ("eq", t) (iMembers info) = memberCall info c t [a, b] CEnum
  | Just why <- missingMember info "eq" t = failWith why
  | Just (_, f) <- Erase.erasedField (iUnions info) t = eqExpr info f a b          -- ERASE-1: the field is the value
  | isStringT t = return ("fmn_str_eq(" ++ a ++ ", " ++ b ++ ")")
  | otherwise =
      case clsOf info t of
        CUnit -> return "1"
        CRef -> call
        CStruct _ -> call
        CF64 -> return ("fmn_f_eq(" ++ a ++ ", " ++ b ++ ")")      -- SMALL-2: Float and Float32 (runtime/fmn_num.h)
        _ -> return ("(" ++ a ++ " == " ++ b ++ ")")
  where
    call = do { h <- helper (HEq t); return (h ++ "(" ++ a ++ ", " ++ b ++ ")") }


-- | (A4b, A3b review A1) a type with a written member reached by the structural code without the member's clone in the
-- table: the specializer missed a use, and the structural code would silently ignore the member
missingMember :: Info -> String -> MType -> Maybe String
missingMember info member t =
  case t of
    TyCon tid _ | Set.member (member, tid) (iOwn info) ->
      Just ("internal: the type " ++ Derived.mtypeSource t ++ " has its own `" ++ member ++ "`, but the specializer did not request its clone for the structural code that reaches it")
    _ -> Nothing


-- an expression for the sign of the comparison of two values at an exact type: Int, Char, Float, String, and
-- tuples and lists of these (a and b are atoms)
cmpExpr :: Info -> MType -> String -> String -> CG String
cmpExpr info t a b =
  case t of
    _ | Just c <- Map.lookup ("compare", t) (iMembers info) -> do { r <- memberCall info c t [a, b] CEnum; return ("((int)" ++ r ++ " - 1)") }
    _ | Just why <- missingMember info "compare" t -> failWith why
    TyCon "elm/core:Basics.Int" [] -> return ("fmn_i_cmp(" ++ a ++ ", " ++ b ++ ")")
    TyCon "elm/core:Char.Char" [] -> return ("fmn_i_cmp((int64_t)" ++ a ++ ", (int64_t)" ++ b ++ ")")
    TyCon "elm/core:Basics.Float" [] -> return ("fmn_f_cmp(" ++ a ++ ", " ++ b ++ ")")
    -- (A4b) False < True; () has one value
    TyCon "elm/core:Basics.Bool" [] -> return ("fmn_i_cmp((int64_t)(" ++ a ++ " != 0), (int64_t)(" ++ b ++ " != 0))")
    TyUnit -> return ("((void)" ++ a ++ ", (void)" ++ b ++ ", 0)")
    -- ERASE-1: a derived `compare` (or a Set's) is that of the field; any other type has none (the helper says so)
    TyCon n _ | Just (_, f) <- Erase.erasedField (iUnions info) t, Set.member ("compare", t) (iDerived info) || n == "elm/core:Set.Set" -> cmpExpr info f a b
    TyCon n [] | Just sz <- Sized.sizedEnabled (iUnions info) n -> return (Sized.cmpC sz a b)    -- the overlay only (E3c review M1)
    _ | isStringT t -> return ("fmn_str_cmp(" ++ a ++ ", " ++ b ++ ")")
    _ -> do { h <- helper (HCmp t); return (h ++ "(" ++ a ++ ", " ++ b ++ ")") }


-- | (A4b) an expression for the structural hash (uint64_t) of a value of an exact type (an atom): a written `hash` member is
-- called; the scalars inline; everything else a helper per type (Firmiana.Mono.Derived)
hashExpr :: Info -> MType -> String -> CG String
hashExpr info t a =
  case t of
    _ | Just c <- Map.lookup ("hash", t) (iMembers info) -> do { r <- memberCall info c t [a] CI64; return ("(uint64_t)" ++ r) }
    _ | Just why <- missingMember info "hash" t -> failWith why
    TyCon "elm/core:Basics.Int" [] -> return ("fmn_hash_mix((uint64_t)" ++ a ++ ")")
    TyCon "elm/core:Char.Char" [] -> return ("fmn_hash_mix((uint64_t)" ++ a ++ ")")
    TyCon "elm/core:Basics.Float" [] -> return ("fmn_hash_f64(" ++ a ++ ")")
    TyCon "elm/core:Basics.Bool" [] -> return ("fmn_hash_mix((uint64_t)(" ++ a ++ " != 0))")
    TyUnit -> return ("((void)" ++ a ++ ", fmn_hash_mix(0u))")
    -- ERASE-1: the hash of the constructor (number 0) and the field, the same number as when the type has an object
    TyCon n _ | Just (_, f) <- Erase.erasedField (iUnions info) t, Set.member ("hash", t) (iDerived info) || n == "elm/core:Set.Set" ->
      do  h <- hashExpr info f a
          return ("fmn_hash_combine(fmn_hash_mix(0u), " ++ h ++ ")")
    TyCon n [] | Just sz <- Sized.sizedEnabled (iUnions info) n ->    -- the overlay only (E3c review M1)
      return (if Sized.isFloat sz then "fmn_hash_f64((double)" ++ a ++ ")" else "fmn_hash_mix((uint64_t)(int64_t)" ++ a ++ ")")
    _ | isStringT t -> return ("fmn_hash_bytes((const uint8_t *)FMN_STR(" ++ a ++ ")->data, FMN_STR(" ++ a ++ ")->len)")
    _ -> do { h <- helper (HHash t); return (h ++ "(" ++ a ++ ")") }


-- (A3b, docs/A3B-PLAN.md section 2) the member of a type inside a container (Firmiana.Mono.ContainerMembers): a direct call of its
-- clone (the specializer made one of two parameters for every member, one for `hash`).  The helpers borrow their arguments, so
-- an owned parameter gets a count of its own first (--rc); the clone consumes it.  The result is the Bool (eq), the Order (LT 0,
-- EQ 1, GT 2) or the Int (hash).
memberCall :: Info -> CloneId -> MType -> [String] -> Class -> CG String
memberCall info c t xs res =
  case Map.lookup c (iClones info) of
    Just d | isFunction d, map snd (mdParams d) == map (const cls) xs, mdResult d == res ->
      do  rcMode <- gets gRc
          args <- forM (zip xs (paramOwns d)) $ \(x, own) ->
            if rcMode && own == Owned
              then do { v <- fresh "mv"; emit (classType cls ++ " " ++ v ++ " = " ++ x ++ ";"); dupVars' cls v; return v }
              else return x
          r <- fresh "mr"
          emit (classType res ++ " " ++ r ++ " = " ++ functionName d ++ "(" ++ List.intercalate ", " args ++ ");")
          return r
    Just d -> failWith ("internal: the member clone " ++ mdName d ++ " that the structural code at " ++ mtypeText t ++ " calls does not take " ++ show (length xs) ++ " arguments of class " ++ show cls)
    Nothing -> failWith ("internal: the member clone that the structural code at " ++ mtypeText t ++ " calls is not in the program")
  where
    cls = clsOf info t
