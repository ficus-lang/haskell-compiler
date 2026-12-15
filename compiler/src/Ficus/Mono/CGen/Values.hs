{-# OPTIONS_GHC -Wall #-}
{-# LANGUAGE PatternGuards #-}
module Ficus.Mono.CGen.Values
  ( allocSitesOn
  , setWhat
  , sitePre
  , sitePost
  , siteBlock
  , structFields
  , adapt
  , adaptOwn
  , unpackDrops
  , specCode
  , freeToken
  , dupVars
  , dropVars
  , dupVars'
  , adaptPure
  , variable
  , allocObj
  , allocObjCold
  , nullary
  , nullaryOwned
  , allocObjAt
  , siteName
  , structField
  , tagOf
  , fl
  , readF
  )
  where


-- Ficus.Mono.CGen: values and ownership: boxing, dup and drop, allocation and its site counters, fields of objects.


import Control.Monad (forM, forM_, when)
import Control.Monad.State.Strict (gets, modify')
import Data.Char (isAlphaNum)
import qualified Data.List as List
import qualified Data.Set as Set
import System.Environment (lookupEnv)
import System.IO.Unsafe (unsafePerformIO)
import Ficus.Mono.Class
import Ficus.Mono.Ir
import Ficus.Mono.Layout

import Ficus.Mono.CGen.Base (G(..), CG, Info(..), emit, indented, declare, local, failWith, fresh, clsOf)
import Ficus.Mono.CGen.CText (unusedOkS, boxedClass)
import qualified Ficus.Mono.MtMode as MtMode



-- ALLOCATION SITE COUNTERS (H16 W3 follow up). Only with FICUS_ALLOC_SITES=1 in the environment of the compiler: every allocation made by the
-- generated code (objects, closures with captures, list cells of the append helper) is bracketed by FIC_SITE_PRE / FIC_SITE_POST, every
-- function and value initialiser starts with FIC_ENTER(). The macros are defined in a block after the first line of the C text; they are
-- empty unless the C is compiled with -DFIC_SITES, so the instrumented text is an ordinary program too. Without the environment variable
-- nothing is emitted and the C text is the one of a compiler without this code. Build for the counts: -DFIC_SITES -DFIC_NO_POOL
-- -Wl,--wrap=free (the free calls are seen, and an object freed in the activation that allocated it is counted apart); the report
-- (FIC_SITE lines on stderr) is printed at exit. Allocations of the runtime kernels (partial applications, vectors, strings) have no site:
-- the line FIC_SITE_TOTAL gives the difference.
{-# NOINLINE allocSitesOn #-}
allocSitesOn :: Bool
allocSitesOn = unsafePerformIO (fmap (== Just "1") (lookupEnv "FICUS_ALLOC_SITES"))


setWhat :: String -> CG ()
setWhat w = modify' (\g -> g { gWhat = w })


sitePre :: String -> CG (Maybe Int)
sitePre what
  | not allocSitesOn = return Nothing
  | otherwise =
      do  fn <- gets gWhere
          site <- gets gSite
          n <- gets gSiteN
          modify' (\g -> g { gSiteN = n + 1, gSiteTab = (what ++ "\t" ++ fn ++ "\t" ++ site) : gSiteTab g })
          emit "FIC_SITE_PRE();"
          return (Just n)


sitePost :: Maybe Int -> String -> CG ()
sitePost Nothing _ = return ()
sitePost (Just n) o = emit ("FIC_SITE_POST(" ++ show n ++ ", " ++ o ++ ");")


siteBlock :: [String] -> [String]
siteBlock tab =
  [ "#ifdef FIC_SITES"
  , "#include <stdint.h>"
  , "#define FIC_NSITES " ++ show (max 1 (length tab))
  , "static size_t fic_site_cnt[FIC_NSITES], fic_site_exec[FIC_NSITES], fic_site_fsame[FIC_NSITES], fic_site_fother[FIC_NSITES], fic_site_t0;"
  , "static const char *const fic_site_name[FIC_NSITES] = {" ++ (if null tab then "\"\"" else List.intercalate ", " (map show tab)) ++ "};"
  , "static uint64_t fic_fr_cur, fic_fr_ctr;"
  , "typedef struct { uint64_t prev; } fic_fr_t;"
  , "static fic_fr_t fic_fr_enter(void) { fic_fr_t f; f.prev = fic_fr_cur; fic_fr_cur = ++fic_fr_ctr; return f; }"
  , "static void fic_fr_leave(fic_fr_t *f) { fic_fr_cur = f->prev; }"
  , "typedef struct { void *p; uint64_t frame; uint32_t site; } fic_se;      /* p: NULL empty, (void *)1 deleted */"
  , "static fic_se *fic_st; static size_t fic_st_cap, fic_st_used, fic_st_live;"
  , "extern void __real_free(void *);"
  , "static size_t fic_st_h(void *p, size_t cap) { return (size_t)((((uint64_t)(uintptr_t)p >> 4) * 0x9E3779B97F4A7C15ull) >> 28) & (cap - 1); }"
  , "static void fic_st_grow(void) {"
  , "  size_t ocap = fic_st_cap, ncap = ocap == 0 ? ((size_t)1 << 20) : (fic_st_live * 4 >= ocap ? ocap * 2 : ocap), i;"
  , "  fic_se *o = fic_st, *n = (fic_se *)calloc(ncap, sizeof(fic_se));"
  , "  if (n == NULL) abort();"
  , "  fic_st = n; fic_st_cap = ncap; fic_st_used = 0;"
  , "  for (i = 0; i < ocap; i++) if (o[i].p != NULL && o[i].p != (void *)1) {"
  , "    size_t j = fic_st_h(o[i].p, ncap); while (n[j].p != NULL) j = (j + 1) & (ncap - 1);"
  , "    n[j] = o[i]; fic_st_used++;"
  , "  }"
  , "  if (o != NULL) __real_free(o);"
  , "}"
  , "static void fic_st_put(void *p, uint32_t site) {"
  , "  size_t m, i, t = (size_t)-1; int isnew = 1;"
  , "  if ((fic_st_used + 1) * 2 > fic_st_cap) fic_st_grow();"
  , "  m = fic_st_cap - 1;"
  , "  for (i = fic_st_h(p, fic_st_cap);; i = (i + 1) & m) {"
  , "    void *q = fic_st[i].p;"
  , "    if (q == p) { t = i; isnew = 0; break; }"
  , "    if (q == (void *)1) { if (t == (size_t)-1) t = i; continue; }"
  , "    if (q == NULL) { if (t == (size_t)-1) { t = i; fic_st_used++; } break; }"
  , "  }"
  , "  if (isnew) fic_st_live++;"
  , "  fic_st[t].p = p; fic_st[t].site = site; fic_st[t].frame = fic_fr_cur;"
  , "}"
  , "void __wrap_free(void *p) {"
  , "  if (p != NULL && fic_st_cap != 0) {"
  , "    size_t m = fic_st_cap - 1, i;"
  , "    for (i = fic_st_h(p, fic_st_cap);; i = (i + 1) & m) {"
  , "      void *q = fic_st[i].p;"
  , "      if (q == NULL) break;"
  , "      if (q == p) {"
  , "        if (fic_st[i].frame == fic_fr_cur) fic_site_fsame[fic_st[i].site]++; else fic_site_fother[fic_st[i].site]++;"
  , "        fic_st[i].p = (void *)1; fic_st_live--; break;"
  , "      }"
  , "    }"
  , "  }"
  , "  __real_free(p);"
  , "}"
  , "static void fic_site_report(void) {"
  , "  size_t i, sum = 0;"
  , "  for (i = 0; i < FIC_NSITES; i++) if (fic_site_exec[i] != 0) {"
  , "    sum += fic_site_cnt[i];"
  , "    fprintf(stderr, \"FIC_SITE %zu\\t%zu\\t%zu\\t%zu\\t%zu\\t%s\\n\", i, fic_site_cnt[i], fic_site_exec[i], fic_site_fsame[i], fic_site_fother[i], fic_site_name[i]);"
  , "  }"
  , "  fprintf(stderr, \"FIC_SITE_TOTAL allocs %zu attributed %zu\\n\", fic_total_allocs, sum);"
  , "}"
  , "__attribute__((constructor)) static void fic_site_init(void) { atexit(fic_site_report); }"
  , "#define FIC_ENTER() fic_fr_t fic_fr __attribute__((cleanup(fic_fr_leave))) = fic_fr_enter()"
  , "#define FIC_SITE_PRE() (fic_site_t0 = fic_total_allocs)"
  , "#define FIC_SITE_POST(n, o) (fic_site_cnt[n] += fic_total_allocs - fic_site_t0, fic_site_exec[n]++, fic_st_put((void *)(o), (uint32_t)(n)))"
  , "#else"
  , "#define FIC_ENTER()"
  , "#define FIC_SITE_PRE() ((void)0)"
  , "#define FIC_SITE_POST(n, o) ((void)0)"
  , "#endif"
  ]


-- the field classes of a struct class (for the elements, if the class is not one)
structFields :: Class -> [MExpr] -> [Class]
structFields c xs =
  case c of
    CStruct fs -> fs
    _ -> map (boxedClass . mRep) xs


-- a value of class `from` where `to` is wanted. A struct goes into a heap object where an unconstrained
-- variable, a closure word or an array element holds it, and comes out again
adapt :: Class -> Class -> String -> CG String
adapt from to v
  | from == to = return v
  | CStruct _ <- from, CRef <- to =
      do  t <- variable from v
          allocObj' [from] "FIC_TAG_BOX" [t]
  | CRef <- from, CStruct fs <- to =
      do  t <- variable from v
          when (null fs) (emit ("(void)" ++ t ++ ";"))          -- an empty struct reads nothing from the box
          return (unboxExpr to t)
  | otherwise = failWith ("internal: no conversion from " ++ classTag from ++ " to " ++ classTag to)


-- `adapt` for a value that is owned (an argument, the result of a call): a struct that comes out of a box takes a count on each
-- reference component and gives the box up (without counts it is the same view as `adapt`)
adaptOwn :: Class -> Class -> String -> CG String
adaptOwn from to v =
  do  rcMode <- gets gRc
      case (from, to) of
        (CRef, CStruct _) | rcMode ->
          do  t <- variable from v
              s <- variable to (unboxExpr to t)
              dupVars' to s
              emit ("fic_drop(" ++ t ++ ");")
              return s
        _ -> adapt from to v


-- | the leaves of a dying struct that no pattern variable takes over are dropped
unpackDrops :: String -> Class -> [(String, Class, [Int])] -> CG ()
unpackDrops s c bs =
  let taken = concat [ ix | (_, _, ix) <- bs ]
  in local s >>= \x -> forM_ (zip [0 :: Int ..] (refPaths c x)) (\(k, p) -> when (k `notElem` taken) (emit ("fic_drop(" ++ p ++ ");")))


-- | drop specialization (S4, Ficus.Mono.Rc `specBranch`): a unique cell gives its fields to the pattern variables (the other reference
-- fields are dropped) and becomes the reuse token, or is freed when there is no token; a shared cell is dup'd into the variables and
-- loses one count
specCode :: String -> [Class] -> [(String, Class, Int)] -> Maybe String -> CG ()
specCode s fcs bs mt =
  do  x <- local s
      let cell = "((" ++ objType fcs ++ " *)(" ++ x ++ "))"
      let moved = [ i | (_, _, i) <- bs ]
      token <- mapM declare mt
      forM_ token (\t -> emit ("fic_ref " ++ t ++ " = NULL; (void)" ++ t ++ ";"))
      mtOn <- gets gMt
      emit ("if (" ++ MtMode.rcIsOne mtOn x ++ ") {")
      indented $
        do  forM_ [ i | (i, CRef) <- zip [0 :: Int ..] fcs, i `notElem` moved ] (\i -> emit ("fic_drop(" ++ fieldRead classType fcs i cell ++ ");"))
            case token of
              Just t -> emit (t ++ " = " ++ x ++ ";")
              Nothing -> emit ("fic_free_obj(" ++ x ++ ");")
      emit "} else {"
      indented $
        do  forM_ bs (\(v, c, _) -> local v >>= dupVars' c)
            emit ("fic_drop_shared(" ++ x ++ ");")
      emit "}"


freeToken :: String -> CG ()
freeToken t = local t >>= \x -> emit ("if (" ++ x ++ " != NULL) fic_free_obj(" ++ x ++ ");")


dupVars :: [(String, Class)] -> CG ()
dupVars vs = mapM_ (\(n, c) -> local n >>= dupVars' c) vs


dropVars :: [(String, Class)] -> CG ()
dropVars vs = mapM_ (\(n, c) -> local n >>= \x -> mapM_ (\p -> emit ("fic_drop(" ++ p ++ ");")) (refPaths c x)) vs


dupVars' :: Class -> String -> CG ()
dupVars' c v = mapM_ (\p -> emit ("fic_dup(" ++ p ++ ");")) (refPaths c v)


-- the same for a pure `v` (a path into an object that is read only when a test has succeeded): no statements
adaptPure :: Class -> Class -> String -> CG String
adaptPure from to v
  | CRef <- from, CStruct _ <- to = return (unboxExpr to v)
  | otherwise = adapt from to v


unboxExpr :: Class -> String -> String
unboxExpr c v = fieldRead classType [c] 0 ("((" ++ objType [c] ++ " *)(" ++ v ++ "))")


-- the value in a variable (a plain name can be used several times)
variable :: Class -> String -> CG String
variable c v
  | not (null v) && all (\ch -> isAlphaNum ch || ch == '_') v = return v
  | otherwise =
      do  t <- fresh "u"
          emit ((if c == CRef then "fic_ref" else classType c) ++ " " ++ t ++ unusedOkS c ++ " = " ++ v ++ ";")
          return t


-- a heap object of a constructor or a list cell: header (tag) and fields
allocObj :: [Class] -> Int -> [String] -> CG String
allocObj [] tag [] = nullaryOwned tag
allocObj cs tag vals = allocObj' cs (show tag ++ "u") vals


-- nullary constructors are static immortal objects, one per tag (`fic_nul0` and `fic_nul1` are in fic_base.h)
nullary :: Int -> CG String
nullary tag =
  do  modify' (\g -> g { gNullary = Set.insert tag (gNullary g) })
      return ("(&fic_nul" ++ show tag ++ ")")


-- an owned reference to the static nullary object (with counts, a dup of an immortal object)
nullaryOwned :: Int -> CG String
nullaryOwned tag =
  do  p <- nullary tag
      rcMode <- gets gRc
      when rcMode (emit ("fic_dup(" ++ p ++ ");"))
      return p


allocObj' :: [Class] -> String -> [String] -> CG String
allocObj' = allocObjAt Nothing


-- an object built in the cell of a reuse token (a fresh one when the token is empty)
allocObjAt :: Maybe String -> [Class] -> String -> [String] -> CG String
allocObjAt = allocObjWith "fic_alloc"


-- | R2c-small 6: the cell of a long list literal (see `genExpr`): the allocation is the call of a function that is not inlined
-- (`fic_alloc_cold`, runtime/fic_base.h), so that 22,000 cells in one function do not each carry the inlined allocator (gcc took 57 s
-- and made a 2.2 MB program of `CompilerIssue2281LongLineListTest`, 7 s and 0.5 MB with the call)
allocObjCold :: [Class] -> Int -> [String] -> CG String
allocObjCold cs tag = allocObjWith "fic_alloc_cold" Nothing cs (show tag ++ "u")


allocObjWith :: String -> Maybe String -> [Class] -> String -> [String] -> CG String
allocObjWith allocFn token cs tag vals =
  do  o <- fresh "o"
      vals' <- forM (zip cs vals) (\(c, v) -> case c of { CStruct _ -> variable c v; _ -> return v })
      let size = "sizeof(" ++ objType cs ++ ")"
      let call = maybe (allocFn ++ "(" ++ size ++ ", " ++ tag ++ ", " ++ show (nptrOf cs) ++ ")")
                       (\t -> "fic_reuse(" ++ t ++ ", " ++ size ++ ", " ++ tag ++ ", " ++ show (nptrOf cs) ++ ")") token
      what <- gets gWhat
      modify' (\g -> g { gWhat = "" })
      ms <- sitePre (if null what then "other object, tag " ++ tag ++ maybe "" (const " (reuse)") token else what)
      emit (objType cs ++ " *" ++ o ++ " = (" ++ objType cs ++ " *)" ++ call ++ ";")
      sitePost ms o
      forM_ (zip [0 :: Int ..] vals') (\(i, v) -> mapM_ emit (fieldStores cs i o v))
      return ("(&" ++ o ++ "->h)")


-- the name of a definition as the user wrote it (`Main.step`; a lifted function has the name of its definition)
siteName :: MDef -> String
siteName d =
  let n = mdName d
  in maybe n id (List.stripPrefix "author/project:" n)


-- the fields of a struct class (tuple or record), the value of field i of `v` at its own class
structField :: Info -> Class -> MType -> Int -> String -> CG String
structField info sc ty i v =
  case sc of
    CStruct fcs -> adapt (fcs !! i) (clsOf info ty) (v ++ ".f" ++ show i)
    _ -> failWith "internal: a tuple or record that is not a struct"


tagOf :: String -> String
tagOf x = "((fic_hdr *)(" ++ x ++ "))->tag"


-- the value of field i of the object `p` (a pointer to the object struct, evaluated several times)
fl :: [Class] -> Int -> String -> String
fl = fieldRead classType


-- field i of the object `p` as a value of class `target` (a struct is unboxed)
readF :: [Class] -> Int -> String -> Class -> CG String
readF cs i p target = adapt (cs !! i) target (fl cs i p)
