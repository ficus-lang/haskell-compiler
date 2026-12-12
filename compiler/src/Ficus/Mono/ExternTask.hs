{-# OPTIONS_GHC -Wall #-}
{-# LANGUAGE PatternGuards #-}
module Ficus.Mono.ExternTask
  ( TaskSig(..)
  , isTaskDef
  , taskSymbol
  , signature
  , slotC, slotMk, argFrom, outC, outInit, outWord, isRef
  , calleeId
  , parseCalleeId
  , helperText
  , callText
  , marker
  , runtimeBefore
  , runtimeAfter
  , runtimeAfterWith
  )
  where


-- Ficus (FFI-e1, docs/FFI-DESIGN.md FFI-D6, FFI-D7): the C side of a synchronous `extern task` (AST.ExternTask).
--
--     extern task "fic_fs_size" fileSize : String -> Task Int Int
--
-- A use `fileSize p` makes a task and calls nothing: the generated `fic_ffit_fic_fs_size(p)` keeps the arguments in a closure (a
-- String is counted, a scalar is copied) and returns `andThen closure (succeed ())`, the runtime's form of an operation that runs as
-- a step of its process (T1a's fic_conc_op_task). When the process runs the task, the closure calls the shim with D2's argument
-- mapping and two out parameters, and returns the task it continues with:
--
--     int fic_fs_size(const char *p, size_t n, int64_t *ok, int64_t *err);     /* 0 = succeed with *ok, else fail with *err */
--
-- The out parameter of a `()` value or of a `Never` error is left out; a failure of a task whose error type is `Never` ends the program
-- with a message. A String result is built by the shim with fic_ffi_string. Every argument is borrowed by the call (FFI-D3) and
-- released with the task; a shim that keeps a pointer past its return is wrong as for a pure extern.
--
-- FFI-D7: the call is made inside a step of the scheduler, so a synchronous extern must not call fic_port_send or fic_port_send_json
-- (fic_app_start fails on a second call anyway). Debug builds (no NDEBUG) record the running symbol (fic_ffi_in_extern,
-- runtime/fic_ffi_task.h) and those two entries crash with a message when it is set (runtime/fic_ffi_task_ports.h wraps them; the runtime's own calls go to the unwrapped
-- functions). Release builds do not check.


import qualified Data.List as List

import qualified AST.Canonical as Can
import qualified AST.ExternTask as AstTask
import qualified Reporting.Annotation as A
import Ficus.Mono.Class (MType(..))
import Ficus.Mono.CRuntime (ffiTaskPortsRuntime, ffiTaskRuntime, ffiTaskRuntimeMt)
import Ficus.Mono.Extern (FfiType(..), argC, classify, display, protoMarker, scalarC)
import qualified Ficus.Mono.MtCall as MtCall
import qualified Ficus.Mono.Sized as Sized


-- | the arguments, the error (Nothing: Never) and the value (Nothing: ())
data TaskSig = TaskSig [FfiType] (Maybe FfiType) (Maybe FfiType)
  deriving (Eq, Show)


-- | the canonical definition is an extern task
isTaskDef :: Can.Def -> Bool
isTaskDef def =
  case def of
    Can.TypedDef _ _ [] (A.At _ (Can.VarKernel home n)) _ | Just _ <- AstTask.taskSymbolOf home n -> True
    Can.Def _ [] (A.At _ (Can.VarKernel home n)) | Just _ <- AstTask.taskSymbolOf home n -> True
    _ -> False


-- | FFI-e2: the symbol of an extern task as its kernel id keeps it: `?sym` for `extern task async` (Ficus.Mono.ExternAsync)
taskSymbol :: Can.Def -> Maybe String
taskSymbol def =
  case def of
    Can.TypedDef _ _ [] (A.At _ (Can.VarKernel home n)) _ -> AstTask.taskSymbolOf home n
    Can.Def _ [] (A.At _ (Can.VarKernel home n)) -> AstTask.taskSymbolOf home n
    _ -> Nothing


-- | the signature of an extern task at its (monomorphic) type, or why the type is not one
signature :: String -> MType -> Either String TaskSig
signature what t =
  let (args, res) = peel t
  in
  case res of
    TyCon "elm/core:Platform.Task" [e, v] ->
      case [ x | x <- args, classify x == Nothing ] of
        bad : _ -> Left (what ++ ": the argument type `" ++ display bad ++ "` cannot cross the C FFI. " ++ allowed)
        [] ->
          case (errType e, valType v) of
            (Left why, _) -> Left why
            (_, Left why) -> Left why
            (Right er, Right va) -> Right (TaskSig (concatMap (\x -> maybe [] (: []) (classify x)) args) er va)
    _ ->
      Left (what ++ " is an `extern task`, so its type must end in `Task error value`; it is `" ++ display t ++ "`. A C function"
            ++ " without effects is a pure `extern` (without `task`)")
  where
    peel (TyFun a b) = let (as, r) = peel b in (a : as, r)
    peel x = ([], x)
    allowed = "An extern task takes Int, Float, Bool, Char, String, Bytes, the sized integers (Int8 .. Word64) and Float32"
    errType e =
      case e of
        TyCon "elm/core:Basics.Never" [] -> Right Nothing
        _ | Just f <- classify e -> Right (Just f)
        _ -> Left (what ++ ": the error type `" ++ display e ++ "` cannot cross the C FFI: the error of an extern task is one of"
                   ++ " the scalar types (Int, Float, Bool, Char, a sized integer), String, Bytes, or Never. Map it to your own error type"
                   ++ " with Task.mapError")
    valType v =
      case v of
        TyUnit -> Right Nothing
        _ | Just f <- classify v -> Right (Just f)
        _ -> Left (what ++ ": the value type `" ++ display v ++ "` cannot cross the C FFI: the value of an extern task is one of"
                   ++ " the scalar types, String, Bytes, or (). A record, a tuple, a list or a custom type is built from those with Task.map")


-- | the kernel id of a use of an extern task (Ficus.Mono.Ir.MKernel): `ficus-ffi-task:<arity>:<symbol>`
calleeId :: Int -> String -> String
calleeId arity sym = "ficus-ffi-task:" ++ show arity ++ ":" ++ sym


parseCalleeId :: String -> Maybe (Int, String)
parseCalleeId cid =
  case List.stripPrefix "ficus-ffi-task:" cid of
    Just rest ->
      case break (== ':') rest of
        (digits@(_ : _), ':' : sym) | all (`elem` "0123456789") digits -> Just (read digits, sym)
        _ -> Nothing
    Nothing -> Nothing


-- | the text in every program that has an extern task (CGen includes runtime/fic_ffi_task.h when it is there)
marker :: String
marker = "fic_ffit_"


-- the C type of a slot as the helper takes it (the call site converts)
slotC :: FfiType -> String
slotC t =
  case t of
    FString -> "fic_ref"
    FBytes -> "fic_ref"
    FFloat -> "double"
    FSized Sized.F32 -> "double"
    _ -> "int64_t"


slotMk :: FfiType -> String -> String
slotMk t v =
  case t of
    _ | isRef t -> "fic_w_p(" ++ v ++ ")"
    _ | slotC t == "double" -> "fic_w_d(" ++ v ++ ")"
    _ -> "fic_w_i(" ++ v ++ ")"


-- the C argument(s) of the shim from the kept word
argFrom :: FfiType -> String -> [String]
argFrom t w =
  case t of
    FString -> ["FIC_STR(" ++ w ++ ".p)->data", "(size_t)FIC_STR(" ++ w ++ ".p)->len"]
    FBytes -> ["(const uint8_t *)FIC_VEC(" ++ w ++ ".p)->data", "(size_t)FIC_VEC(" ++ w ++ ".p)->len"]
    FInt -> [w ++ ".i"]
    FFloat -> [w ++ ".d"]
    FSized Sized.F32 -> ["(float)(" ++ w ++ ".d)"]
    _ -> ["(" ++ scalarC t ++ ")(" ++ w ++ ".i)"]


-- the type of an out parameter's variable, its initial value, and the task value (word, is a reference) made from it
outC :: FfiType -> String
outC t = if isRef t then "fic_ref" else scalarC t

outInit :: FfiType -> String
outInit t = if isRef t then "NULL" else "0"


-- | a reference value (IO-d: Bytes as String)
isRef :: FfiType -> Bool
isRef t = t == FString || t == FBytes

outWord :: FfiType -> String -> (String, Bool)
outWord t v =
  case t of
    FString -> ("fic_w_p(" ++ v ++ ")", True)
    FBytes -> ("fic_w_p(" ++ v ++ ")", True)
    FInt -> ("fic_w_i(" ++ v ++ ")", False)
    FFloat -> ("fic_w_d(" ++ v ++ ")", False)
    FBool -> ("fic_w_b((uint8_t)(" ++ v ++ " != 0))", False)
    FChar -> ("fic_w_c(fic_ffi_char(" ++ v ++ "))", False)
    FSized Sized.F32 -> ("fic_w_d((double)(" ++ v ++ "))", False)
    FSized _ -> ("fic_w_i((int64_t)(" ++ v ++ "))", False)


-- | the prototype of the shim and the helper of the symbol (one text, written once at HELPER_MARK); `mt`: an MT program, where the
-- user's C is called on the loop thread (T1c-4, Ficus.Mono.MtCall)
helperText :: Bool -> String -> TaskSig -> String
helperText mt sym (TaskSig args er va) =
  unlines $
    [ "extern int " ++ sym ++ "(" ++ (if null protoArgs then "void" else List.intercalate ", " protoArgs) ++ "); " ++ protoMarker
    -- W2: the generic walks read the references packed after the code pointer; the words w are 8 bytes (not where packed references
    -- are on wasm32), so the string arguments are also kept in r (the same pointers, one count each: the walks release r)
    , "typedef struct { fic_hdr h; const fic_code *code; " ++ (if nref > 0 then "fic_ref r[" ++ show nref ++ "]; " else "")
        ++ "fic_word w[" ++ show (max 1 n) ++ "]; } " ++ ty ++ ";"
    , "static fic_word " ++ entry ++ "(fic_ref self, fic_word u) {"
    , "  " ++ ty ++ " *c = (" ++ ty ++ " *)self;"
    ]
    ++ [ "  " ++ outC t ++ " ok = " ++ outInit t ++ ";" | Just t <- [va] ]
    ++ [ "  " ++ outC t ++ " err = " ++ outInit t ++ ";" | Just t <- [er] ]
    ++
    [ "  int r;"
    , "  (void)u; (void)c;"
    ]
    ++ MtCall.onLoop mt sym ++
    [ "  FIC_FFI_ENTER(\"" ++ sym ++ "\");"
    , "  r = " ++ sym ++ "(" ++ List.intercalate ", " callArgs ++ ");"
    , "  FIC_FFI_LEAVE();"
    , "  if (r == 0) {"
    ]
    ++ (case va of
          Nothing -> [ "    return fic_w_p(fic_task_succeed(FIC_W_UNIT, 0));" ]
          Just t ->
            let (w, isref) = outWord t "ok"
            in [ "    if (ok == NULL) fic_ffi_task_novalue(\"" ++ sym ++ "\");" | isref ]
               ++ [ "    return fic_w_p(fic_task_succeed(" ++ w ++ ", " ++ (if isref then "1" else "0") ++ "));" ])
    ++ [ "  }" ]
    ++ (case er of
          Nothing -> [ "  fic_ffi_task_never(\"" ++ sym ++ "\");", "  return fic_w_p(fic_task_succeed(FIC_W_UNIT, 0));" ]
          Just t ->
            let (w, isref) = outWord t "err"
            in [ "  if (err == NULL) fic_ffi_task_novalue(\"" ++ sym ++ "\");" | isref ]
               ++ [ "  return fic_w_p(fic_task_fail(" ++ w ++ ", " ++ (if isref then "1" else "0") ++ "));" ])
    ++
    [ "}"
    , "static const fic_code " ++ code ++ " = { (void (*)(void))" ++ entry ++ ", 1u FIC_CODE_OWN0 };"
    , "static fic_ref " ++ maker ++ "(" ++ (if n == 0 then "void" else List.intercalate ", " [ slotC t ++ " a" ++ show i | (i, t) <- indexed ]) ++ ") {"
    , "  " ++ ty ++ " *c = (" ++ ty ++ " *)fic_alloc(sizeof(" ++ ty ++ "), FIC_TAG_CLOSURE, " ++ show nref ++ ");"
    , "  c->code = &" ++ code ++ ";"
    ]
    ++ [ "  c->w[0] = fic_w_i(0);" | n == 0 ]
    ++ [ "  FIC_RC_DUP(a" ++ show i ++ "); c->r[" ++ show k ++ "] = a" ++ show i ++ "; c->w[" ++ show k ++ "] = " ++ slotMk t ("a" ++ show i) ++ ";"
       | (k, (i, t)) <- zip [0 :: Int ..] stored, isRef t ]
    ++ [ "  c->w[" ++ show k ++ "] = " ++ slotMk t ("a" ++ show i) ++ ";" | (k, (i, t)) <- zip [0 :: Int ..] stored, not (isRef t) ]
    ++
    [ "  return fic_task_and_then(&c->h, fic_task_succeed(FIC_W_UNIT, 0));"
    , "}"
    ]
  where
    n = length args
    indexed = zip [0 :: Int ..] args
    -- the references first (the header counts them), then the scalars
    stored = [ x | x@(_, t) <- indexed, isRef t ] ++ [ x | x@(_, t) <- indexed, not (isRef t) ]
    nref = length [ () | t <- args, isRef t ]
    slotOf i = case List.findIndex ((== i) . fst) stored of { Just k -> k; Nothing -> 0 }
    callArgs =
      concat [ argFrom t ("c->w[" ++ show (slotOf i) ++ "]") | (i, t) <- indexed ]
      ++ [ "&ok" | Just _ <- [va] ] ++ [ "&err" | Just _ <- [er] ]
    protoArgs =
      concatMap argC args
      ++ [ outC t ++ " *" | Just t <- [va] ] ++ [ outC t ++ " *" | Just t <- [er] ]
    ty = "fic_ffit_" ++ sym ++ "_t"
    entry = "fic_ffit_" ++ sym ++ "_entry"
    code = "fic_ffit_" ++ sym ++ "_code"
    maker = "fic_ffit_" ++ sym


-- | the C expression of a use: the task (owned); the arguments are atoms in their slot representation
callText :: String -> TaskSig -> [String] -> String
callText sym (TaskSig args _ _) vals =
  "fic_ffit_" ++ sym ++ "(" ++ List.intercalate ", " (zipWith arg args vals) ++ ")"
  where
    arg t v = if isRef t then v else "(" ++ slotC t ++ ")(" ++ v ++ ")"


-- | before the scheduler (only with an extern task and ports): the three host entries of runtime/fic_ports.h are renamed, so that the
-- wrappers of runtime/fic_ffi_task_ports.h (after it) take their names
runtimeBefore :: String -> Bool -> String
runtimeBefore body usesPorts
  | usesPorts && marker `List.isInfixOf` body =
      "#define fic_port_send fic_port_send_unchecked              /* FFI-e1: runtime/fic_ffi_task_ports.h */\n"
      ++ "#define fic_port_send_json fic_port_send_json_unchecked\n"
  | otherwise = ""


-- | after the ports runtime: the support of extern tasks, and with ports the checked host entries
runtimeAfter :: String -> Bool -> String
runtimeAfter = runtimeAfterWith False ""


-- | the same with a text between runtime/fic_ffi_task.h and the checked host entries (FFI-e2: Ficus.Mono.ExternAsync.runtimeMid);
-- `workers`: an MT program with Concurrent's scheduler (T1c-3)
runtimeAfterWith :: Bool -> String -> String -> Bool -> String
runtimeAfterWith workers mid body usesPorts
  | marker `List.isInfixOf` body = (if workers then ffiTaskRuntimeMt else ffiTaskRuntime ++ MtCall.withoutWorkers body) ++ "\n" ++ mid ++ (if usesPorts then ffiTaskPortsRuntime ++ "\n" else "")
  | otherwise = ""
