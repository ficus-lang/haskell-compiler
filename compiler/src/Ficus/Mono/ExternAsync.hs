{-# OPTIONS_GHC -Wall #-}
{-# LANGUAGE PatternGuards #-}
module Ficus.Mono.ExternAsync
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


-- Ficus (FFI-e2, docs/FFI-DESIGN.md FFI-D6, FFI-D7): the C side of an asynchronous `extern task async` (AST.ExternTask.asyncBody).
--
--     extern task async "fx_fetch" fetch : String -> Task String String
--
-- A use `fetch u` makes a binding of kind FIC_BIND_FFI that holds the arguments (a String counted, a scalar copied) and the static
-- descriptor of the symbol; it calls nothing. When the process runs the binding, runtime/fic_ffi_async.h takes a token, parks the
-- process (as Process.sleep does) and calls the start function written here, which calls the shim with D2's argument mapping, the out
-- parameters of FFI-e1 and the token:
--
--     int fx_fetch(const char *p, size_t n, fic_str *ok, fic_str *err, fic_ffi_pending pt);
--
-- 0 or 1: finished at once, exactly as the synchronous form (the process continues in the same turn, queued behind the others);
-- FIC_FFI_PENDING: the shim keeps pt and completes it later, from any thread, with fic_ffi_succeed* / fic_ffi_fail_* (the value class
-- of the type: int, float, string, bytes, or none for ()); it may register a cancel with fic_ffi_on_cancel. The completion is posted
-- and applied by the loop at the top of a later turn (`done` builds the task from the posted value). A kill of the waiting process
-- frees the token and calls the cancel once; a later completion is ignored.
--
-- The scheduler hooks are text patches of runtime/fic_sched.h (`patchSched`), only in programs with an asynchronous extern (as
-- Concurrent's and IO's): the C of every other program is unchanged. WASM: refused at `make` (`wasmRefusal`): the reactor parks on
-- the host's token path (W2b), whose requests are answered by JavaScript, not by C in the module, and WASI has no threads.


import qualified Data.List as List

import Ficus.Mono.CRuntime (ffiAsyncRuntime)
import Ficus.Mono.Extern (FfiType(..), argC, protoMarker, scalarC)
import Ficus.Mono.ExternTask (TaskSig(..), argFrom, isRef, outC, outInit, outWord, slotC, slotMk)
import qualified Ficus.Mono.Sized as Sized


-- | the symbol of the kernel id is an asynchronous one (`?sym`, AST.ExternTask.asyncMark)
isAsyncSym :: String -> Bool
isAsyncSym sym = take 1 sym == "?"


-- | the C symbol (without the mark)
cSymbol :: String -> String
cSymbol sym = if isAsyncSym sym then drop 1 sym else sym


-- the value class of runtime/fic_ffi_async.h (FIC_FFIA_*) of a value or error type (Nothing: () for a value, Never for an error)
cls :: Bool -> Maybe FfiType -> String
cls isValue t =
  case t of
    Nothing -> if isValue then "FIC_FFIA_UNIT" else "FIC_FFIA_NONE"
    Just FString -> "FIC_FFIA_STRING"
    Just FBytes -> "FIC_FFIA_BYTES"
    Just FFloat -> "FIC_FFIA_FLOAT"
    Just (FSized Sized.F32) -> "FIC_FFIA_FLOAT"
    Just _ -> "FIC_FFIA_INT"


-- the word of a posted value (i: int64_t, d: double, s: the built String or Bytes) and whether it is a reference
postedWord :: FfiType -> (String, Bool)
postedWord t =
  case t of
    FString -> ("fic_w_p(s)", True)
    FBytes -> ("fic_w_p(s)", True)
    FFloat -> ("fic_w_d(d)", False)
    FSized Sized.F32 -> outWord t "(float)(d)"
    _ -> outWord t ("(" ++ scalarC t ++ ")(i)")


-- | the prototype of the shim, the start and done functions, the descriptor and the maker (one text, written once at HELPER_MARK)
helperText :: String -> TaskSig -> String
helperText sym0 (TaskSig args er va) =
  unlines $
    [ "extern int " ++ sym ++ "(" ++ List.intercalate ", " protoArgs ++ "); " ++ protoMarker
    , "typedef struct { fic_hdr h; " ++ (if nref > 0 then "fic_ref r[" ++ show nref ++ "]; " else "")
        ++ "fic_word w[" ++ show (max 1 nscal) ++ "]; } " ++ ty ++ ";"
    , "static int " ++ start ++ "(fic_ref self, fic_ffi_pending pt, fic_ref *task) {"
    , "  " ++ ty ++ " *c = (" ++ ty ++ " *)self;"
    ]
    ++ [ "  " ++ outC t ++ " ok = " ++ outInit t ++ ";" | Just t <- [va] ]
    ++ [ "  " ++ outC t ++ " err = " ++ outInit t ++ ";" | Just t <- [er] ]
    ++
    [ "  int r;"
    , "  (void)c;"
    , "  FIC_FFI_ENTER(\"" ++ sym ++ "\");"
    , "  r = " ++ sym ++ "(" ++ List.intercalate ", " callArgs ++ ");"
    , "  FIC_FFI_LEAVE();"
    , "  if (r == FIC_FFI_PENDING) return 0;"
    , "  if (r == 0) {"
    ]
    ++ (case va of
          Nothing -> [ "    *task = fic_task_succeed(FIC_W_UNIT, 0);" ]
          Just t ->
            let (w, isref) = outWord t "ok"
            in [ "    if (ok == NULL) fic_ffi_task_novalue(\"" ++ sym ++ "\");" | isref ]
               ++ [ "    *task = fic_task_succeed(" ++ w ++ ", " ++ bit isref ++ ");" ])
    ++ [ "    return 1;", "  }" ]
    ++ (case er of
          Nothing -> [ "  fic_ffi_task_never(\"" ++ sym ++ "\");", "  *task = fic_task_succeed(FIC_W_UNIT, 0);" ]
          Just t ->
            let (w, isref) = outWord t "err"
            in [ "  if (err == NULL) fic_ffi_task_novalue(\"" ++ sym ++ "\");" | isref ]
               ++ [ "  *task = fic_task_fail(" ++ w ++ ", " ++ bit isref ++ ");" ])
    ++ [ "  return 1;", "}" ]
    ++
    [ "static fic_ref " ++ done ++ "(int ok, int64_t i, double d, fic_ref s) {"
    , "  (void)i; (void)d; (void)s;"
    ]
    ++ (case va of
          Nothing -> [ "  if (ok) return fic_task_succeed(FIC_W_UNIT, 0);" ]
          Just t -> let (w, isref) = postedWord t in [ "  if (ok) return fic_task_succeed(" ++ w ++ ", " ++ bit isref ++ ");" ])
    ++ (case er of
          Nothing -> [ "  return fic_task_succeed(FIC_W_UNIT, 0);     /* not reached: a Never error is refused before */" ]
          Just t -> let (w, isref) = postedWord t in [ "  return fic_task_fail(" ++ w ++ ", " ++ bit isref ++ ");" ])
    ++
    [ "}"
    , "static const fic_ffia_desc " ++ desc ++ " = { \"" ++ sym ++ "\", " ++ start ++ ", " ++ done ++ ", " ++ cls True va ++ ", "
        ++ cls False er ++ " };"
    , "static fic_ref " ++ maker ++ "(" ++ (if n == 0 then "void" else List.intercalate ", " [ slotC t ++ " a" ++ show i | (i, t) <- indexed ]) ++ ") {"
    , "  " ++ ty ++ " *c = (" ++ ty ++ " *)fic_alloc(sizeof(" ++ ty ++ "), FIC_TAG_FFIA_ARGS, " ++ show nref ++ ");"
    ]
    ++ [ "  c->w[0] = fic_w_i(0);" | nscal == 0 ]
    ++ [ "  FIC_RC_DUP(a" ++ show i ++ "); c->r[" ++ show k ++ "] = a" ++ show i ++ ";" | (k, (i, _)) <- zip [0 :: Int ..] refs ]
    ++ [ "  c->w[" ++ show k ++ "] = " ++ slotMk t ("a" ++ show i) ++ ";" | (k, (i, t)) <- zip [0 :: Int ..] scals ]
    ++
    [ "  return fic_task_bind_new(FIC_BIND_FFI, fic_w_p(&c->h), fic_w_p((fic_ref)(void *)&" ++ desc ++ "), 1, 0);"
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
        (Just k, _) | t == FString -> ["FIC_STR(c->r[" ++ show k ++ "])->data", "(size_t)FIC_STR(c->r[" ++ show k ++ "])->len"]
        (Just k, _) -> ["(const uint8_t *)FIC_VEC(c->r[" ++ show k ++ "])->data", "(size_t)FIC_VEC(c->r[" ++ show k ++ "])->len"]
        (_, Just k) -> argFrom t ("c->w[" ++ show k ++ "]")
        _ -> []
    callArgs =
      concat [ argOf i t | (i, t) <- indexed ]
      ++ [ "&ok" | Just _ <- [va] ] ++ [ "&err" | Just _ <- [er] ] ++ [ "pt" ]
    protoArgs =
      concatMap argC args
      ++ [ outC t ++ " *" | Just t <- [va] ] ++ [ outC t ++ " *" | Just t <- [er] ] ++ [ "fic_ffi_pending" ]
    ty = "fic_ffit_" ++ sym ++ "_t"
    start = "fic_ffit_" ++ sym ++ "_start"
    done = "fic_ffit_" ++ sym ++ "_done"
    desc = "fic_ffit_" ++ sym ++ "_desc"
    maker = "fic_ffit_" ++ sym


-- | the C expression of a use: the task (owned); the arguments are atoms in their slot representation
callText :: String -> TaskSig -> [String] -> String
callText sym0 (TaskSig args _ _) vals =
  "fic_ffit_" ++ cSymbol sym0 ++ "(" ++ List.intercalate ", " (zipWith arg args vals) ++ ")"
  where
    arg t v = if isRef t then v else "(" ++ slotC t ++ ")(" ++ v ++ ")"


-- | the generated text has an asynchronous extern task
usesAsync :: String -> Bool
usesAsync body = "static const fic_ffia_desc " `List.isInfixOf` body


-- | runtime/fic_sched.h (after the other patches) with the hooks of runtime/fic_ffi_async.h
patchSched :: String -> Either String String
patchSched text =
  do  t1 <- replaceOnce
              "  if (b == NULL) { fic_tm_cancel(p); return; }\n"
              "  if (b == NULL) { if (p->timer >= FIC_FFIA_BASE) { fic_ffia_cancel(p); return; } fic_tm_cancel(p); return; }   /* FFI-e2: a kill */\n"
              text
      t2 <- replaceOnce
              "  case FIC_BIND_SLEEP: fic_tm_add(p, NULL, fic_timer_delay(b->ms), 0); break;\n"
              "  case FIC_BIND_FFI: fic_ffia_start(p, b); break;                 /* FFI-e2: an asynchronous extern task */\n  case FIC_BIND_SLEEP: fic_tm_add(p, NULL, fic_timer_delay(b->ms), 0); break;\n"
              t1
      t3 <- replaceOnce
              "static FIC_UNUSED void fic_sched_run(void) {\n"
              "static void fic_sched_run_timers(void) {                         /* FFI-e2: fic_sched_run below waits for the tokens */\n"
              t2
      t4 <- replaceOnce
              "    fic_timer t = fic_tm[0];\n"
              "    fic_timer t;\n    if (fic_ffia_drain()) continue;                             /* FFI-e2: the posted completions first */\n    t = fic_tm[0];\n"
              t3
      t5 <- replaceOnce
              "        nanosleep(&d, NULL);\n"
              "        (void)d; fic_ffia_wait(w);                               /* FFI-e2: a post ends the wait */\n"
              t4
      t6 <- replaceOnce
              "/* ---- ports (step 7;"
              (unlines
                [ "/* FFI-e2: the timers; then, while an extern task is pending, wait for a post and run it */"
                , "static FIC_UNUSED void fic_sched_run(void) {"
                , "  for (;;) {"
                , "    fic_sched_run_timers();"
                , "    if (fic_ffia_live == 0 || fic_ffia_stopped()) break;"
                , "    fic_ffia_wait(-1.0);"
                , "    fic_ffia_drain();"
                , "  }"
                , "}"
                , ""
                ] ++ "/* ---- ports (step 7;")
              t5
      t7 <- replaceOnce
              "static FIC_UNUSED void fic_platform_teardown(void) {\n  int i;\n"
              "static FIC_UNUSED void fic_platform_teardown(void) {\n  int i;\n  fic_ffia_teardown();                                              /* FFI-e2: the pending tokens */\n"
              t6
      return (header ++ t7)
  where
    header =
      "/* FFI-e2: fic_sched.h with the hooks of runtime/fic_ffi_async.h (Ficus.Mono.ExternAsync.patchSched) */\n"
      ++ "#define FIC_BIND_FFI 66u\n#define FIC_FFIA_BASE 16\n"
      ++ "static size_t fic_ffia_live;\nstatic int fic_ffia_drain(void);\nstatic void fic_ffia_wait(double ms);\n"
      ++ "static void fic_ffia_start(void *p, void *b);\nstatic void fic_ffia_cancel(void *p);\nstatic void fic_ffia_teardown(void);\n"
      ++ "static int fic_ffia_stopped(void);\n"


replaceOnce :: String -> String -> String -> Either String String
replaceOnce old new text =
  case breakOn text of
    Just (a, b) | Nothing <- breakOn b -> Right (a ++ new ++ b)
    _ -> Left ("internal: ExternAsync.patchSched: the scheduler text has not exactly one `" ++ takeWhile (/= '\n') (dropWhile (== ' ') old) ++ "`")
  where
    breakOn s = go "" s
      where
        go acc r
          | old `List.isPrefixOf` r = Just (reverse acc, drop (length old) r)
          | otherwise = case r of { [] -> Nothing; c : r' -> go (c : acc) r' }


-- | before runtime/fic_ffi_task.h: its re-entrancy check is renamed, so that the one the checked host entries call (runtime/
-- fic_ffi_async.h) also refuses a call from another thread (FFI-D7, debug builds); fic_ffi_task.h's text itself is unchanged
runtimePre :: String -> String
runtimePre body
  | usesAsync body = "#define fic_ffi_reentry fic_ffi_reentry_sync          /* FFI-e2: runtime/fic_ffi_async.h */\n"
  | otherwise = ""


-- | between runtime/fic_ffi_task.h and its checked host entries
runtimeMid :: String -> String
runtimeMid body
  | usesAsync body = "#undef fic_ffi_reentry\nstatic void fic_ffi_reentry(const char *entry);\n"
  | otherwise = ""


-- | after runtime/fic_ffi_task.h (and its port wrappers): the support of asynchronous extern tasks
runtimeAfter :: String -> String
runtimeAfter body
  | usesAsync body = ffiAsyncRuntime ++ "\n"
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
    syms = [ takeWhile (/= '"') (drop 1 (dropWhile (/= '"') l)) | l <- lines body, "static const fic_ffia_desc " `List.isPrefixOf` l ]
