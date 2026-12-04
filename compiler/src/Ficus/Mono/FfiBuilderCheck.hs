module Ficus.Mono.FfiBuilderCheck
  ( patchBuilders
  )
  where

-- R2 #4: the value builders that a shim calls (fic_ffi_string, runtime/fic_ffi_impl.h; fic_ffi_vector_alloc, runtime/fic_ffi_vec.h;
-- fic_ffi_bytes, runtime/fic_ffi_bytes.h) allocate from the non-atomic allocator, so they belong to the program's thread. A program
-- with an asynchronous extern task (Ficus.Mono.ExternAsync: the only one whose shims have host threads) gets, in each of them, the
-- debug-build thread check of runtime/fic_ffi_async.h (fic_ffia_thread_check: once the loop thread is known; -DNDEBUG: nothing),
-- which ends the program with a message instead of corrupting the heap. Every other program's C is unchanged.

import qualified Data.List as List


-- | one of the three runtime texts: in a program with asynchronous extern tasks (`async`), the builder it defines starts with the
-- check (a prototype first: runtime/fic_ffi_async.h comes later); a text that defines none of them is returned as it is
patchBuilders :: Bool -> String -> String
patchBuilders async text
  | not async = text
  | otherwise =
      case [ h | h <- heads, h `List.isInfixOf` text ] of
        [] -> text
        hs -> proto ++ foldl insert text hs
  where
    heads =
      [ "fic_ref fic_ffi_string(const char *p0, size_t n) {\n"
      , "fic_ref fic_ffi_vector_alloc(int elem, size_t n, void **data) {\n"
      , "fic_ref fic_ffi_bytes(const uint8_t *p, size_t n) {\n"
      ]
    proto = "static void fic_ffia_thread_check(const char *entry);     /* R2 #4: runtime/fic_ffi_async.h */\n"
    insert t h =
      case breakOn h t of
        Just (a, b) -> a ++ h ++ "  fic_ffia_thread_check(\"" ++ name h ++ "\");     /* R2 #4: the program's thread only */\n" ++ b
        Nothing -> t
    name h = takeWhile (/= '(') (drop (length "fic_ref ") h)


breakOn :: String -> String -> Maybe (String, String)
breakOn pat = go ""
  where
    go acc r
      | pat `List.isPrefixOf` r = Just (reverse acc, drop (length pat) r)
      | otherwise = case r of { [] -> Nothing; c : r' -> go (c : acc) r' }
