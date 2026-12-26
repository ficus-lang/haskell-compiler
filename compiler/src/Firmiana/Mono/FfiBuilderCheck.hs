module Firmiana.Mono.FfiBuilderCheck
  ( patchBuilders
  )
  where

-- R2 #4: the value builders that a shim calls (fmn_ffi_string, runtime/fmn_ffi_impl.h; fmn_ffi_vector_alloc, runtime/fmn_ffi_vec.h;
-- fmn_ffi_bytes, runtime/fmn_ffi_bytes.h) allocate from the non-atomic allocator, so they belong to the program's thread. A program
-- with an asynchronous extern task (Firmiana.Mono.ExternAsync: the only one whose shims have host threads) gets, in each of them, the
-- debug-build thread check of runtime/fmn_ffi_async.h (fmn_ffia_thread_check: once the loop thread is known; -DNDEBUG: nothing),
-- which ends the program with a message instead of corrupting the heap. Every other program's C is unchanged.

import qualified Data.List as List
import Data.List.Utils (breakOn)


-- | one of the three runtime texts: in a program with asynchronous extern tasks (`async`), the builder it defines starts with the
-- check (a prototype first: runtime/fmn_ffi_async.h comes later); a text that defines none of them is returned as it is
patchBuilders :: Bool -> String -> String
patchBuilders async text
  | not async = text
  | otherwise =
      case [ h | h <- heads, h `List.isInfixOf` text ] of
        [] -> text
        hs -> proto ++ foldl insert text hs
  where
    heads =
      [ "fmn_ref fmn_ffi_string(const char *p0, size_t n) {\n"
      , "fmn_ref fmn_ffi_vector_alloc(int elem, size_t n, void **data) {\n"
      , "fmn_ref fmn_ffi_bytes(const uint8_t *p, size_t n) {\n"
      ]
    proto = "static void fmn_ffia_thread_check(const char *entry);     /* R2 #4: runtime/fmn_ffi_async.h */\n"
    insert t h =
      case breakOn h t of
        Just (a, b) -> a ++ h ++ "  fmn_ffia_thread_check(\"" ++ name h ++ "\");     /* R2 #4: the program's thread only */\n" ++ b
        Nothing -> t
    name h = takeWhile (/= '(') (drop (length "fmn_ref ") h)
