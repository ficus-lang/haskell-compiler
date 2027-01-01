-- | (FIX-FIELDS) the order of a record's fields, for every place that has the field names as Strings.
--
-- It is the order of Elm's `Name` (AST.Prim.Name, `instance Ord`: the length in BYTES, then the bytes), so the order of `Map.toList` over
-- the canonical fields. The struct layout, the exact types (`TyRecord`), the layouts of rows, `Debug.toString` and the JSON of ports follow
-- it. `(length n, n)` on a String is NOT this order: `é` is one character and two bytes, so `{ é : Int, ab : Int }` is ab, é. Sort field
-- names with these functions only.
--
-- t5: a String there is UTF-8 and its `length` counts UTF-16 units. Nothing here counts: the name is made a `Name` again, and both
-- `instance Ord Name` compare bytes (Bytes.compareFast; kernel/Compiler/AST/Prim/Name.fmn, t5_text.c).
module Firmiana.Mono.FieldOrder
  ( nameOrder
  , sortFields
  , sortFieldsBy
  )
  where


import qualified Data.List as List

import qualified AST.Prim.Name as N
import qualified String as S


-- | the sort key of a name
nameOrder :: String -> N.Name
nameOrder = N.fromString . S.fromChars


-- | fields by name, in the order of the record's struct
sortFields :: [(String, a)] -> [(String, a)]
sortFields = sortFieldsBy fst


-- | the same for elements that hold the name elsewhere
sortFieldsBy :: (a -> String) -> [a] -> [a]
sortFieldsBy name = List.sortOn (nameOrder . name)
