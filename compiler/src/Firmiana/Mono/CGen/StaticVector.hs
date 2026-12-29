{-# OPTIONS_GHC -Wall #-}
module Firmiana.Mono.CGen.StaticVector
  ( vectorDef
  , vectorCheck
  )
  where


-- Firmiana H22-3 (docs/H22-DESIGN.md section 3.2): the C text of a static Vector, and of its check in verify mode.
--
-- The object is a fmn_vector of runtime/fmn_rt.h with its elements in place: { header, esize, spare, len, cap, desc, elements },
-- the elements at offset 40 on 32 and 64 bit targets (FMN_PAD32), flat, in the C type that Firmiana.Mono.VecStore gives the
-- element (a sized type at its natural width). The data is rounded up to whole 8 byte words as FMN_VECTOR_BYTES does (the union
-- with uint64_t), which the word views of a byte vector read. A vector without elements has no data member. cap = len. The header's
-- count is FMN_IMMORTAL, so the vector is never unique: every update copies it (runtime/fmn_vector.h).


-- | the definition of the vector `name`: the element's C type, the descriptor (C text), the elements' initialisers
vectorDef :: String -> String -> String -> [String] -> String
vectorDef name ty desc elements =
  let n = length elements
      count = show n
      member =
        if n == 0 then ""
        else " union { " ++ ty ++ " e[" ++ count ++ "]; uint64_t w[(" ++ count ++ " * sizeof(" ++ ty ++ ") + 7) / 8]; } data;"
      values =
        if n == 0 then ""
        else ", .data = { { " ++ commas elements ++ " } }"
      nptr = if desc == "NULL" then "0" else "1"
  in "static struct FMN_ALIAS { fmn_hdr h; uint32_t esize; uint32_t spare; int64_t len; int64_t cap; const fmn_vdesc *desc; FMN_PAD32(pad)"
     ++ member ++ " } " ++ name ++ " = { .h = { FMN_IMMORTAL, FMN_TAG_VECTOR, " ++ nptr ++ ", 0 }, .esize = (uint32_t)sizeof(" ++ ty
     ++ "), .len = " ++ count ++ ", .cap = " ++ count ++ ", .desc = " ++ desc ++ values ++ " };"


commas :: [String] -> String
commas xs =
  case xs of
    [] -> ""
    [x] -> x
    x : rest -> x ++ ", " ++ commas rest


-- | the body of the checker of the vector `name` (the lines between its braces): the header, the length, the element size and the
-- descriptor, then the elements. `checks` gives the condition of element i from the C texts of the computed and the static
-- element; Nothing: scalars, compared as bytes (a Float by its bits).
vectorCheck :: String -> String -> Int -> Maybe [String -> String -> String] -> [String]
vectorCheck name ty n checks =
  [ "  const fmn_vector *p = (const fmn_vector *)a, *q = (const fmn_vector *)&" ++ name ++ ";"
  , "  if (a == &q->h) return 1;"
  , "  if (!(a->tag == q->h.tag && a->nptr == q->h.nptr && p->len == q->len && p->len == " ++ show n
      ++ " && p->esize == q->esize && p->desc == q->desc)) return 0;" ]
  ++ case checks of
       Nothing ->
         [ if n == 0 then "  return 1;" else "  return memcmp(p->data, q->data, " ++ show n ++ " * sizeof(" ++ ty ++ ")) == 0;" ]
       Just cs ->
         [ "  if (!(" ++ c (element "p" i) (element "q" i) ++ ")) return 0;" | (i, c) <- zip [0 :: Int ..] cs ]
         ++ [ "  return 1;" ]
  where
    element v i = "(((const " ++ ty ++ " *)(const void *)" ++ v ++ "->data)[" ++ show i ++ "])"
