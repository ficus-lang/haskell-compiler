{-# OPTIONS_GHC -Wall #-}
{-# LANGUAGE PatternGuards #-}
module Firmiana.Mono.ExternAsync
  ( isAsyncSym
  , cSymbol
  , helperText
  , callText
  , usesAsync
  , patchSched
  , runtimePre
  , runtimeMid
  , runtimeAfter
  , wasmRefusal
  )
  where


-- Firmiana (FFI-e2, docs/FFI-DESIGN.md FFI-D6, FFI-D7): the C side of an asynchronous `extern task async` (AST.ExternTask.asyncBody).
--
--     extern task async "fx_fetch" fetch : String -> Task String String
--
-- A use `fetch u` makes a binding of kind FMN_BIND_FFI that holds the arguments (a String counted, a scalar copied) and the static
-- descriptor of the symbol; it calls nothing. When the process runs the binding, runtime/fmn_ffi_async.h takes a token, parks the
-- process (as Process.sleep does) and calls the start function written here, which calls the shim with D2's argument mapping, the out
-- parameters of FFI-e1 and the token:
--
--     int fx_fetch(const char *p, size_t n, fmn_str *ok, fmn_str *err, fmn_ffi_pending pt);
--
-- 0 or 1: finished at once, exactly as the synchronous form (the process continues in the same turn, queued behind the others);
-- FMN_FFI_PENDING: the shim keeps pt and completes it later, from any thread, with fmn_ffi_succeed* / fmn_ffi_fail_* (the value class
-- of the type: int, float, string, bytes, or none for ()); it may register a cancel with fmn_ffi_on_cancel. The completion is posted
-- and applied by the loop at the top of a later turn (`done` builds the task from the posted value). A kill of the waiting process
-- frees the token and calls the cancel once; a later completion is ignored.
--
-- The scheduler hooks are text patches of runtime/fmn_sched.h (`patchSched`), only in programs with an asynchronous extern (as
-- Concurrent's and IO's): the C of every other program is unchanged. WASM: refused at `make` (`wasmRefusal`): the reactor parks on
-- the host's token path (W2b), whose requests are answered by JavaScript, not by C in the module, and WASI has no threads.


import qualified Data.List as List

import Firmiana.Mono.CRuntime (ffiAsyncRuntime, ffiAsyncRuntimeMt)
import Firmiana.Mono.Extern (FfiType(..), argC, protoMarker, scalarC)
import Firmiana.Mono.ExternTask (TaskSig(..), argFrom, isRef, outC, outInit, outWord, slotC, slotMk)
import qualified Firmiana.Mono.Sized as Sized
import Data.List.Utils (breakOn)


-- | the symbol of the kernel id is an asynchronous one (`?sym`, AST.ExternTask.asyncMark)
isAsyncSym :: String -> Bool
isAsyncSym sym = take 1 sym == "?"


-- | the C symbol (without the mark)
cSymbol :: String -> String
cSymbol sym = if isAsyncSym sym then drop 1 sym else sym


-- the value class of runtime/fmn_ffi_async.h (FMN_FFIA_*) of a value or error type (Nothing: () for a value, Never for an error)
cls :: Bool -> Maybe FfiType -> String
cls isValue t =
  case t of
    Nothing -> if isValue then "FMN_FFIA_UNIT" else "FMN_FFIA_NONE"
    Just FString -> "FMN_FFIA_STRING"
    Just FBytes -> "FMN_FFIA_BYTES"
    Just FFloat -> "FMN_FFIA_FLOAT"
    Just (FSized Sized.F32) -> "FMN_FFIA_FLOAT"
    Just _ -> "FMN_FFIA_INT"


-- the word of a posted value (i: int64_t, d: double, s: the built String or Bytes) and whether it is a reference
postedWord :: FfiType -> (String, Bool)
postedWord t =
  case t of
    FString -> ("fmn_w_p(s)", True)
    FBytes -> ("fmn_w_p(s)", True)
    FFloat -> ("fmn_w_d(d)", False)
    FSized Sized.F32 -> outWord t "(float)(d)"
    _ -> outWord t ("(" ++ scalarC t ++ ")(i)")


-- | the prototype of the shim, the start and done functions, the descriptor and the maker (one text, written once at HELPER_MARK)
helperText :: String -> TaskSig -> String
helperText sym0 (TaskSig args er va) =
  unlines $
    [ "extern int " ++ sym ++ "(" ++ List.intercalate ", " protoArgs ++ "); " ++ protoMarker
    , "typedef struct { fmn_hdr h; " ++ (if nref > 0 then "fmn_ref r[" ++ show nref ++ "]; " else "")
        ++ "fmn_word w[" ++ show (max 1 nscal) ++ "]; } " ++ ty ++ ";"
    , "static int " ++ start ++ "(fmn_ref self, fmn_ffi_pending pt, fmn_ref *task) {"
    , "  " ++ ty ++ " *c = (" ++ ty ++ " *)self;"
    ]
    ++ [ "  " ++ outC t ++ " ok = " ++ outInit t ++ ";" | Just t <- [va] ]
    ++ [ "  " ++ outC t ++ " err = " ++ outInit t ++ ";" | Just t <- [er] ]
    ++
    [ "  int r;"
    , "  (void)c;"
    , "  FMN_FFI_ENTER(\"" ++ sym ++ "\");"
    , "  r = " ++ sym ++ "(" ++ List.intercalate ", " callArgs ++ ");"
    , "  FMN_FFI_LEAVE();"
    , "  if (r == FMN_FFI_PENDING) return 0;"
    , "  if (r == 0) {"
    ]
    ++ (case va of
          Nothing -> [ "    *task = fmn_task_succeed(FMN_W_UNIT, 0);" ]
          Just t ->
            let (w, isref) = outWord t "ok"
            in [ "    if (ok == NULL) fmn_ffi_task_novalue(\"" ++ sym ++ "\");" | isref ]
               ++ [ "    *task = fmn_task_succeed(" ++ w ++ ", " ++ bit isref ++ ");" ])
    ++ [ "    return 1;", "  }" ]
    ++ (case er of
          Nothing -> [ "  fmn_ffi_task_never(\"" ++ sym ++ "\");", "  *task = fmn_task_succeed(FMN_W_UNIT, 0);" ]
          Just t ->
            let (w, isref) = outWord t "err"
            in [ "  if (err == NULL) fmn_ffi_task_novalue(\"" ++ sym ++ "\");" | isref ]
               ++ [ "  *task = fmn_task_fail(" ++ w ++ ", " ++ bit isref ++ ");" ])
    ++ [ "  return 1;", "}" ]
    ++
    [ "static fmn_ref " ++ done ++ "(int ok, int64_t i, double d, fmn_ref s) {"
    , "  (void)i; (void)d; (void)s;"
    ]
    ++ (case va of
          Nothing -> [ "  if (ok) return fmn_task_succeed(FMN_W_UNIT, 0);" ]
          Just t -> let (w, isref) = postedWord t in [ "  if (ok) return fmn_task_succeed(" ++ w ++ ", " ++ bit isref ++ ");" ])
    ++ (case er of
          Nothing -> [ "  return fmn_task_succeed(FMN_W_UNIT, 0);     /* not reached: a Never error is refused before */" ]
          Just t -> let (w, isref) = postedWord t in [ "  return fmn_task_fail(" ++ w ++ ", " ++ bit isref ++ ");" ])
    ++
    [ "}"
    , "static const fmn_ffia_desc " ++ desc ++ " = { \"" ++ sym ++ "\", " ++ start ++ ", " ++ done ++ ", " ++ cls True va ++ ", "
        ++ cls False er ++ " };"
    , "static fmn_ref " ++ maker ++ "(" ++ (if n == 0 then "void" else List.intercalate ", " [ slotC t ++ " a" ++ show i | (i, t) <- indexed ]) ++ ") {"
    , "  " ++ ty ++ " *c = (" ++ ty ++ " *)fmn_alloc(sizeof(" ++ ty ++ "), FMN_TAG_FFIA_ARGS, " ++ show nref ++ ");"
    ]
    ++ [ "  c->w[0] = fmn_w_i(0);" | nscal == 0 ]
    ++ [ "  FMN_RC_DUP(a" ++ show i ++ "); c->r[" ++ show k ++ "] = a" ++ show i ++ ";" | (k, (i, _)) <- zip [0 :: Int ..] refs ]
    ++ [ "  c->w[" ++ show k ++ "] = " ++ slotMk t ("a" ++ show i) ++ ";" | (k, (i, t)) <- zip [0 :: Int ..] scals ]
    ++
    [ "  return fmn_task_bind_new(FMN_BIND_FFI, fmn_w_p(&c->h), fmn_w_p((fmn_ref)(void *)&" ++ desc ++ "), 1, 0);"
    , "}"
    ]
  where
    sym = cSymbol sym0
    n = length args
    indexed = zip [0 :: Int ..] args
    refs = [ x | x@(_, t) <- indexed, isRef t ]
    scals = [ x | x@(_, t) <- indexed, not (isRef t) ]
    nref = length refs
    nscal = length scals
    bit b = if b then "1" else "0"
    argOf i t =
      case (List.findIndex ((== i) . fst) refs, List.findIndex ((== i) . fst) scals) of
        (Just k, _) | t == FString -> ["FMN_STR(c->r[" ++ show k ++ "])->data", "(size_t)FMN_STR(c->r[" ++ show k ++ "])->len"]
        (Just k, _) -> ["(const uint8_t *)FMN_VEC(c->r[" ++ show k ++ "])->data", "(size_t)FMN_VEC(c->r[" ++ show k ++ "])->len"]
        (_, Just k) -> argFrom t ("c->w[" ++ show k ++ "]")
        _ -> []
    callArgs =
      concat [ argOf i t | (i, t) <- indexed ]
      ++ [ "&ok" | Just _ <- [va] ] ++ [ "&err" | Just _ <- [er] ] ++ [ "pt" ]
    protoArgs =
      concatMap argC args
      ++ [ outC t ++ " *" | Just t <- [va] ] ++ [ outC t ++ " *" | Just t <- [er] ] ++ [ "fmn_ffi_pending" ]
    ty = "fmn_ffit_" ++ sym ++ "_t"
    start = "fmn_ffit_" ++ sym ++ "_start"
    done = "fmn_ffit_" ++ sym ++ "_done"
    desc = "fmn_ffit_" ++ sym ++ "_desc"
    maker = "fmn_ffit_" ++ sym


-- | the C expression of a use: the task (owned); the arguments are atoms in their slot representation
callText :: String -> TaskSig -> [String] -> String
callText sym0 (TaskSig args _ _) vals =
  "fmn_ffit_" ++ cSymbol sym0 ++ "(" ++ List.intercalate ", " (zipWith arg args vals) ++ ")"
  where
    arg t v = if isRef t then v else "(" ++ slotC t ++ ")(" ++ v ++ ")"


-- | the generated text has an asynchronous extern task
usesAsync :: String -> Bool
usesAsync body = "static const fmn_ffia_desc " `List.isInfixOf` body


-- | runtime/fmn_sched.h (after the other patches, Loop's included: IO-c moved the wait and the run of posted work there) with the
-- hooks of runtime/fmn_ffi_async.h
patchSched :: String -> Either String String
patchSched text =
  do  t1 <- replaceOnce
              "  if (b == NULL) { fmn_tm_cancel(p); return; }\n"
              "  if (b == NULL) { if (p->timer >= FMN_FFIA_BASE) { fmn_ffia_cancel(p); return; } fmn_tm_cancel(p); return; }   /* FFI-e2: a kill */\n"
              text
      t2 <- replaceOnce
              "  case FMN_BIND_SLEEP: fmn_tm_add(p, NULL, fmn_timer_delay(b->ms), 0); break;\n"
              "  case FMN_BIND_FFI: fmn_ffia_start(p, b); break;                 /* FFI-e2: an asynchronous extern task */\n  case FMN_BIND_SLEEP: fmn_tm_add(p, NULL, fmn_timer_delay(b->ms), 0); break;\n"
              t1
      t3 <- replaceOnce
              "static FMN_UNUSED void fmn_platform_teardown(void) {\n  int i;\n"
              "static FMN_UNUSED void fmn_platform_teardown(void) {\n  int i;\n  fmn_ffia_teardown();                                              /* FFI-e2: the pending tokens */\n"
              t2
      return (header ++ t3)
  where
    header =
      "/* FFI-e2: fmn_sched.h with the hooks of runtime/fmn_ffi_async.h (Firmiana.Mono.ExternAsync.patchSched) */\n"
      ++ "#define FMN_BIND_FFI 66u\n#define FMN_FFIA_BASE 16\n"
      ++ "static FMN_UNUSED size_t fmn_ffia_live;\n"
      ++ "static void fmn_ffia_start(void *p, void *b);\nstatic void fmn_ffia_cancel(void *p);\nstatic void fmn_ffia_teardown(void);\n"


replaceOnce :: String -> String -> String -> Either String String
replaceOnce old new text =
  case breakOn old text of
    Just (a, b) | Nothing <- breakOn old b -> Right (a ++ new ++ b)
    _ -> Left ("internal: ExternAsync.patchSched: the scheduler text has not exactly one `" ++ takeWhile (/= '\n') (dropWhile (== ' ') old) ++ "`")


-- | before runtime/fmn_ffi_task.h: its re-entrancy check is renamed, so that the one the checked host entries call (runtime/
-- fmn_ffi_async.h) also refuses a call from another thread (FFI-D7, debug builds); fmn_ffi_task.h's text itself is unchanged
runtimePre :: String -> String
runtimePre body
  | usesAsync body = "#define fmn_ffi_reentry fmn_ffi_reentry_sync          /* FFI-e2: runtime/fmn_ffi_async.h */\n"
  | otherwise = ""


-- | between runtime/fmn_ffi_task.h and its checked host entries
runtimeMid :: String -> String
runtimeMid body
  | usesAsync body = "#undef fmn_ffi_reentry\nstatic void fmn_ffi_reentry(const char *entry);\n"
  | otherwise = ""


-- | after runtime/fmn_ffi_task.h (and its port wrappers): the support of asynchronous extern tasks (`workers`: T1c-3)
runtimeAfter :: Bool -> String -> String
runtimeAfter workers body
  | usesAsync body = (if workers then ffiAsyncRuntimeMt else ffiAsyncRuntime) ++ "\n"
  | otherwise = ""


-- | `make --target=wasm` of a program with an asynchronous extern task (the generated C text) is refused, naming the symbols
wasmRefusal :: String -> Maybe String
wasmRefusal body
  | usesAsync body =
      Just ("-- EXTERN TASK ASYNC ON WASM\n\nThe asynchronous extern task" ++ (if length syms > 1 then "s " else " ")
            ++ List.intercalate ", " syms ++ (if length syms > 1 then " are" else " is")
            ++ " not supported with --target=wasm: in a WASM module the program waits for the host (JavaScript) on its token"
            ++ " path, and C code in the module has no thread to finish a task later. Use a synchronous `extern task`, or build"
            ++ " for native C.")
  | otherwise = Nothing
  where
    syms = [ takeWhile (/= '"') (drop 1 (dropWhile (/= '"') l)) | l <- lines body, "static const fmn_ffia_desc " `List.isPrefixOf` l ]
