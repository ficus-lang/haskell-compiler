{-# OPTIONS_GHC -Wall #-}
module Firmiana.Mono.Layout
  ( classType
  , classTag
  , leavesOf
  , nptrOf
  , headRefsOf
  , isWide
  , spillStores
  , objType
  , objectDef
  , objectDefWith
  , fieldRead
  , memberOf
  , fieldStores
  , leafPaths
  , refPaths
  , objSizeClass
  )
  where


-- Firmiana, stage (iv) slice S0 (docs/STAGE4-PLAN.md, 2.3 and the amendment of rev 113): the layout of heap objects.
--
-- A heap object is  { header; reference words; scalar words }.  A field whose class is a struct (a tuple or a record) is
-- *flattened*: its leaves (the non-struct classes, in declaration order, depth first) go among the object's words, the
-- reference leaves first. So the generic drop needs no type information: the header's `nptr` is the number of reference
-- leaves and they are the first words after the header (after the code pointer for a closure).
--
-- Leaves are named r0, r1, ... (references) and s0, s1, ... (scalars) in the order of the field list. A struct is rebuilt
-- from its leaves when a field is read, and taken apart into its leaves when a field is stored.


import qualified Data.List as List

import Firmiana.Mono.Class (Class(..))
import qualified Firmiana.Mono.Spill as Spill


classType :: Class -> String
classType c =
  case c of
    CI64 -> "int64_t"
    CF64 -> "double"
    CU32 -> "uint32_t"
    CEnum -> "uint8_t"
    CUnit -> "uint8_t"
    CRef -> "fmn_ref"
    CStruct fs -> "fmn_s_" ++ concatMap classTag fs


classTag :: Class -> String
classTag c =
  case c of
    CI64 -> "i"
    CF64 -> "d"
    CU32 -> "c"
    CEnum -> "e"
    CUnit -> "u"
    CRef -> "p"
    CStruct fs -> "S" ++ concatMap classTag fs ++ "E"


-- the non-struct classes of a class, in declaration order
leavesOf :: Class -> [Class]
leavesOf c =
  case c of
    CStruct fs -> concatMap leavesOf fs
    _ -> [c]


-- the number of reference leaves of a field list
nptrOf :: [Class] -> Int
nptrOf cs = length [ () | CRef <- concatMap leavesOf cs ]


-- the reference words of the object itself, the `nptr` of its header: at most 255 (Firmiana.Mono.Spill)
headRefsOf :: [Class] -> Int
headRefsOf = Spill.headRefs . nptrOf


-- the object has more references than its header can count: some are in spill cells
isWide :: [Class] -> Bool
isWide = Spill.isWide . nptrOf


-- the statements that allocate the spill cells of the new object `o` (none for an object of at most 255 references); they stand
-- before the stores of its fields
spillStores :: [Class] -> String -> [String]
spillStores cs o =
  [ at ++ " = fmn_alloc_cold(sizeof(*" ++ at ++ "), FMN_TAG_BOX, " ++ show size ++ ");"
  | (x, size) <- Spill.spills (nptrOf cs), let at = o ++ "->" ++ x ]


-- the member names of the leaves of each field (a path through a spill cell for some references of a wide object)
leafNames :: [Class] -> [[String]]
leafNames cs = go (Spill.paths (nptrOf cs)) 0 cs
  where
    go :: [String] -> Int -> [Class] -> [[String]]
    go _ _ [] = []
    go refs ns (c : rest) =
      let (names, refs', ns') = foldl step ([], refs, ns) (leavesOf c)
      in reverse names : go refs' ns' rest
    step (acc, refs, ns) leaf =
      case (leaf, refs) of
        (CRef, r : more) -> (r : acc, more, ns)
        _ -> (("s" ++ show ns) : acc, refs, ns + 1)


objType :: [Class] -> String
objType cs = "fmn_o_" ++ concatMap classTag cs


-- the C type of a constructor object (a list cell, a boxed struct, ...): header, references, scalars
objectDef :: [Class] -> String
objectDef cs = objectDefWith "" (objType cs) cs


-- the same with extra members after the header (the code pointer of a closure) and a type name
objectDefWith :: String -> String -> [Class] -> String
objectDefWith extra name cs =
  "typedef struct { fmn_hdr h; " ++ extra
  ++ concatMap ref (Spill.members (nptrOf cs))
  ++ concat [ classType c ++ " " ++ n ++ "; " | (c, n) <- members, c /= CRef ]
  ++ "} " ++ name ++ ";"
  where
    members = zip (concatMap leavesOf cs) (concat (leafNames cs))
    ref m =
      case m of
        Spill.Direct i -> classType CRef ++ " r" ++ show i ++ "; "
        Spill.Spill k size -> "struct { fmn_hdr h; fmn_ref r[" ++ show size ++ "]; } *x" ++ show k ++ "; "


-- the value of field i of the object `p` (an expression of a pointer type to the object's struct); a struct field is
-- rebuilt from its leaves (`p` may be evaluated several times: pass a pure expression)
fieldRead :: (Class -> String) -> [Class] -> Int -> String -> String
fieldRead typeOf cs i p =
  case cs !! i of
    c@(CStruct _) -> "(" ++ typeOf c ++ ")" ++ build c [ p ++ "->" ++ n | n <- names ]
    _ -> p ++ "->" ++ head' names
  where
    names = leafNames cs !! i
    head' ns = case ns of { n : _ -> n; [] -> "r0" }
    nonEmpty t = if null t then "0" else t       -- an empty struct has a pad member: C99 has no empty initializer
    -- nested braces for the struct members of a struct
    build c ns = "{ " ++ nonEmpty (fst (inner c ns)) ++ " }"
    inner c ns =
      case c of
        CStruct fs -> let (parts, rest) = parts' fs ns in (List.intercalate ", " parts, rest)
        _ -> (head' ns, drop 1 ns)
    parts' [] ns = ([], ns)
    parts' (f : fs) ns =
      let (txt, rest) = case f of
                          CStruct _ -> let (t, r) = inner f ns in ("{ " ++ nonEmpty t ++ " }", r)
                          _ -> inner f ns
          (more, rest') = parts' fs rest
      in (txt : more, rest')


-- the member name of field i when it is not a struct
memberOf :: [Class] -> Int -> String
memberOf cs i = case leafNames cs !! i of { n : _ -> n; [] -> "r0" }


-- the statements that store the value `v` (a variable) in field i of the object `p`
fieldStores :: [Class] -> Int -> String -> String -> [String]
fieldStores cs i p v =
  [ p ++ "->" ++ n ++ " = " ++ path ++ ";" | (n, path) <- zip (leafNames cs !! i) (leafPaths (cs !! i) v) ]


-- the leaves of the struct value `v` as C member paths
leafPaths :: Class -> String -> [String]
leafPaths c v =
  case c of
    CStruct fs -> concat [ leafPaths f (v ++ ".f" ++ show k) | (k, f) <- zip [0 :: Int ..] fs ]
    _ -> [v]


-- the C paths of the reference leaves of the value `v` of class `c` (a struct holds one count on each of them)
refPaths :: Class -> String -> [String]
refPaths c v =
  case c of
    CStruct fs -> concat [ refPaths f (v ++ ".f" ++ show k) | (k, f) <- zip [0 :: Int ..] fs ]
    CRef -> [v]
    _ -> []


-- | the size class of a heap object with these field classes, as `fmn_alloc` computes it (8 byte units, at least 2); `Nothing` when the
-- object is too big for the pool (more than FMN_MAX_CLASS = 32 units: it is malloc'd and never reused). The layout is the one of
-- `objectDef`: the 8 byte header, the reference words, then the scalars in declaration order, each aligned to its size.
objSizeClass :: [Class] -> Maybe Int
objSizeClass cs =
  let leaves = concatMap leavesOf cs
      members = [ l | l <- leaves, l == CRef ] ++ [ l | l <- leaves, l /= CRef ]
      size l = case l of { CRef -> 8; CI64 -> 8; CF64 -> 8; CU32 -> 4; _ -> 1 } :: Int
      place off l = let a = size l in ((off + a - 1) `div` a) * a + a
      end = foldl place 8 members
      align = maximum (4 : map size members)
      bytes = ((end + align - 1) `div` align) * align
      units = max 2 ((bytes + 7) `div` 8)
  in if units <= 32 then Just units else Nothing
