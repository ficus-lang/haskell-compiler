{-# OPTIONS_GHC -Wall #-}
{-# LANGUAGE PatternGuards #-}
module Firmiana.Mono.ExternCheck
  ( Check(..)
  , declared
  , size
  , reached
  , prototype
  , header
  )
  where


-- FFI-CHECK: the prototypes that the user's C functions must have, for a check by the C compiler (terminal/src/ShimCheck.hs).
--
-- The generated C has a prototype of each extern too, but the C compiler never sees it beside the shim: a shim of another type was
-- linked, and gave garbage. `header` is the text that is compiled after a shim, in one unit with it. Its prototypes have the types
-- of runtime/fmn_ffi.h (the generated C has fmn_ref for a String, a Vector and Bytes).


import qualified Data.List as List
import qualified Data.Map.Strict as Map
import qualified Data.Set as Set

import qualified AST.Canonical as Can
import qualified Reporting.Annotation as A
import Firmiana.Mono.Extern (FfiType(..), argC, canSymbol, isPolymorphic, protoMarker, scalarC)
import qualified Firmiana.Mono.ExternAsync as ExternAsync
import qualified Firmiana.Mono.ExternTask as ExternTask
import qualified Firmiana.Mono.FfiMap as FfiMap
import Firmiana.Mono.Modules
import Firmiana.Mono.Spec.Types (mtypeOf)
import Type.Dump (Ctx(..), defKeyOf)
import Type.Readout


data Check =
  Check
    { _symbol :: String
    , _result :: String
    , _params :: [String]
    , _module :: String     -- `Main`
    , _row :: Int           -- of the "symbol" in the declaration, its opening quote
    , _col :: Int
    }


-- | the externs of the project's modules (those of the runtime, fmn_..., are not a user's: Firmiana.Mono.Spec.Externs.reservedSymbol)
declared :: [ModuleData] -> [Check]
declared modules =
  [ check
  | m <- modules, mmProject m, d <- mmDefs m
  , Just sym <- [canSymbol d], not ("fmn_" `List.isPrefixOf` sym)
  , Just check <- [checkOf m d sym] ]


checkOf :: ModuleData -> Can.Def -> String -> Maybe Check
checkOf m d sym =
  case Map.lookup (defKeyOf d) (_defs (_typed (mmCtx m))) of
    Just scheme | not (isPolymorphic d), Right t <- mtypeOf Map.empty scheme ->
      let
        (row, col) = position d
        made (result, params) = Check sym result params (drop 1 (dropWhile (/= ':') (mmName m))) row col
      in
      if ExternTask.isTaskDef d
        then either (const Nothing) (Just . made . taskTypes (isAsync d)) (ExternTask.signature sym t)
        else either (const Nothing) (Just . made . pureTypes) (FfiMap.signature sym t)
    _ -> Nothing


isAsync :: Can.Def -> Bool
isAsync d =
  maybe False ExternAsync.isAsyncSym (ExternTask.taskSymbol d)


position :: Can.Def -> (Int, Int)
position d =
  case d of
    Can.TypedDef _ _ _ (A.At (A.Region start _) _) _ -> A.toEditorRowCol start
    Can.Def _ _ (A.At (A.Region start _) _) -> A.toEditorRowCol start


-- | the length of all texts: evaluated early, it lets go of the modules
size :: [Check] -> Int
size checks =
  sum [ length sym + length result + sum (map length params) + length m + row + col | Check sym result params m row col <- checks ]


-- | those that the program calls, each C symbol once (Firmiana.Mono.Spec.Externs: one symbol has one type). The prototypes of the
-- generated C name them (its digest has these lines whole: Firmiana.Mono.CGen.Pieces.kept)
reached :: String -> [Check] -> [Check]
reached generatedC checks =
  if null checks then [] else once [ c | c <- checks, Set.member (_symbol c) called ]
  where
    called = Set.fromList [ symbolIn l | l <- lines generatedC, protoMarker `List.isInfixOf` l ]
    symbolIn l = reverse (takeWhile (/= ' ') (reverse (takeWhile (/= '(') l)))
    once cs = Map.elems (Map.fromListWith (\_ first -> first) [ (_symbol c, c) | c <- cs ])



-- THE C TYPES


pureTypes :: FfiMap.Sig -> (String, [String])
pureTypes (FfiMap.Sig args res) =
  case res of
    FfiMap.ROne r -> (one r, ins)
    FfiMap.RTuple rs -> ("void", ins ++ map (pointerTo . one) rs)
    FfiMap.RMaybe r -> ("int", ins ++ [pointerTo (one r)])
  where
    ins = concatMap arg args
    arg a =
      case a of
        FfiMap.AScalar t -> argC t
        FfiMap.AVector e -> ["const " ++ FfiMap.elC e ++ " *", "size_t"]
    one r =
      case r of
        FfiMap.RScalar t -> valueC t
        FfiMap.RVector _ -> "fmn_ffi_vec"


taskTypes :: Bool -> ExternTask.TaskSig -> (String, [String])
taskTypes async (ExternTask.TaskSig args err ok) =
  ( "int"
  , concatMap argC args
    ++ [ pointerTo (valueC t) | Just t <- [ok] ]
    ++ [ pointerTo (valueC t) | Just t <- [err] ]
    ++ [ "fmn_ffi_pending" | async ]
  )


pointerTo :: String -> String
pointerTo t =
  t ++ " *"


-- | a result, as the shim's author writes it
valueC :: FfiType -> String
valueC t =
  case t of
    FString -> "fmn_str"
    FBytes -> "fmn_ffi_bytes_t"
    _ -> scalarC t


-- | `int64_t demo_add(int64_t, int64_t)`
prototype :: Check -> String
prototype check =
  _result check ++ " " ++ _symbol check ++ paramsC check


paramsC :: Check -> String
paramsC check =
  "(" ++ (if null (_params check) then "void" else List.intercalate ", " (_params check)) ++ ")"



-- THE HEADER


-- | the C text that goes after a shim; each check with the path of its .fmn file.
--
-- * A message names the line of the declaration, and the column of the symbol there (gcc shows that line).
-- * The name is in parentheses, so that a macro of the shim with this name and arguments is not used.
-- * A shim that does not include fmn_ffi.h has no fmn_str: the four types are then macros. The header itself may be beside another
--   shim only, where this file cannot find it.
header :: [(FilePath, Check)] -> String
header checks =
  unlines $
    [ "/* written by fmn make: the C functions that the extern declarations need (compiled after each C source) */"
    , "#include <stddef.h>"
    , "#include <stdint.h>"
    , "#ifndef FMN_FFI_H"
    , "#define fmn_str struct fmn_ffi_string_result *"
    , "#define fmn_ffi_vec struct fmn_ffi_vector_result *"
    , "#define fmn_ffi_bytes_t struct fmn_ffi_bytes_result *"
    , "#define fmn_ffi_pending uint64_t"
    , "#endif"
    , "#ifdef __cplusplus"
    , "extern \"C\" {"
    , "#endif"
    ]
    ++ concatMap declaration checks
    ++
    [ "#ifdef __cplusplus"
    , "}"
    , "#endif"
    ]
  where
    declaration (file, check) =
      [ "extern " ++ _result check
      , "#line " ++ show (_row check) ++ " \"" ++ concatMap escaped file ++ "\""
      , replicate (_col check - 1) ' ' ++ "(" ++ _symbol check ++ ")" ++ paramsC check ++ ";"
      ]
    escaped c =
      case c of
        '\\' -> "\\\\"
        '"' -> "\\\""
        _ -> [c]
