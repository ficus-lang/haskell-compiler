{-# OPTIONS_GHC -Wall #-}
{-# LANGUAGE PatternGuards #-}
module Firmiana.Mono.CGen.Base
  ( G(..)
  , CG
  , Info(..)
  , emit
  , settle
  , loosely
  , indented
  , openFunction
  , scoped
  , declare
  , localName
  , local
  , failWith
  , fresh
  , restart
  , isFunction
  , siteMark
  , HKey(..)
  , failUnit
  , helperMark
  , helper
  , needObj
  , needClass
  , clsOf
  , ctorsOf
  , isStringT
  , isJustV
  )
  where


-- Firmiana.Mono.CGen: State, the per program Info, line output, errors, fresh names and the helper registry.


import Control.Monad.State.Strict (State, gets, modify')
import Data.Char (isAlphaNum)
import qualified Data.Map.Strict as Map
import qualified Data.Set as Set
import Firmiana.Mono.VecStore (Store(..), narrowC)
import Firmiana.Mono.ManagerTable (Slot(..), MapPairs(..))
import Firmiana.Mono.Class
import qualified Firmiana.Mono.CGen.Pieces as Pieces
import qualified Firmiana.Mono.CGen.StableName as StableName
import qualified Firmiana.Mono.Erase as Erase
import Firmiana.Mono.RowShape (substShape)
import Firmiana.Mono.Ir
import Firmiana.Mono.Spec (classOfM)
import Firmiana.Mono.Tail (Jumps)



-- STATE


data G =
  G
    { gOut :: [String]               -- reversed; since the last `settle` or `loosely`
    , gDone :: [Pieces.Piece]        -- CS-3: the C before that, reversed
    , gWords :: Pieces.Words         -- CS-3: the words of the packed pieces (Firmiana.Mono.CGen.Pieces)
    , gIndent :: Int
    , gTmp :: Int                    -- CS-7: from 0 in each function (`restart`)
    , gErrors :: [String]
    , gSelf :: Maybe CloneId         -- the clone being generated (for self tail calls)
    , gSelfParams :: [String]
    , gLooped :: Bool                -- a self tail call was emitted
    , gWhere :: String               -- the clone being generated, for messages
    , gHelpers :: Map.Map HKey String   -- generated helper functions (equality, comparison, list append, sorts) by what they do
    , gPending :: [(HKey, String)]   -- helpers registered and not yet written
    , gProtos :: [String]            -- their prototypes and the extra types they need (written at HELPER_MARK)
    , gExtraObjs :: Set.Set [Class]  -- object layouts used only by helpers
    , gExtraStructs :: Set.Set [Class]
    , gNullary :: Set.Set Int          -- tags whose static nullary object (fmn_nulN) is used
    , gRc :: Bool                      -- the program has counts (--rc): the generated code owns, dups and drops (STAGE4-PLAN)
    , gStrings :: Map.Map String String   -- the static string literals: text to C name
    , gVecDescs :: Set.Set [Class]     -- V1: the struct classes with references that are elements of a Vector (a static descriptor each)
    , gSite :: String                  -- V1: the Elm name of the definition being generated (the FMN_WARN_COPY line names it)
    , gSiteTab :: [String]             -- allocation site counters (FIRMIANA_ALLOC_SITES=1): the labels, reversed
    , gSiteN :: Int
    , gWhat :: String                  -- the label of the next allocation (set by the caller of allocObj, cleared by allocObjAt)
    , gSwitch :: Bool                  -- CASE-sw: a case was written as switch (tag): the program gets CaseSwitch.gccPragma
    , gUniq :: Set.Set String          -- HOIST-1: the locals of the clone being generated that are known unique (its claim's ucNames)
    , gDispatch :: Maybe (String, String)   -- HOIST-1: a loop's test of its vectors and the call of its unique clone (ucDispatch)
    , gFast :: Bool                    -- RANGE-3: the fast loop F is being generated: -DFMN_CHECK tests the index of its writes
    , gJumps :: Jumps                  -- the self tail calls of the body being generated that have no jump yet (Firmiana.Mono.Tail)
    , gMt :: Bool                      -- T1c-2: an MT program (Firmiana.Mono.MtSelect): the MT text of the runtime and of the count tests
    , gNames :: Map.Map String String  -- FIX-samename: the C name of every local variable in scope
    , gLive :: Set.Set String          -- these C names
    , gBlock :: Set.Set String         -- the C names declared so far in the C block being written
    , gRets :: Map.Map (Int, Class) Int     -- CLO-RET: the typed closure entries, (arguments, result) to rsig (CGen.ClosureRet)
    , gSlots :: Map.Map (Int, Int) Int      -- CLO-RET 2: those that return slots, (arguments, number of the type in mpSlots) to rsig
    , gOuts :: Set.Set CloneId              -- CLO-FIX1: the functions that write their result to a place of the caller (CGen.ClosureTail)
    , gColdAlloc :: Bool                    -- COMPAT-FIX2: an initialiser among many (Firmiana.Mono.InitSplit): no inlined allocator
    , gRetOut :: Bool                       -- the body being generated is that of one
    }


type CG a = State G a


data Info =
  Info
    { iClones :: Map.Map CloneId MDef
    , iCaptured :: Map.Map CloneId [(String, Class)]
    , iUnions :: Map.Map String UnionShape
    , iObjs :: Set.Set [Class]       -- the object layouts and struct types the clones define
    , iStructs :: Set.Set [Class]
    , iMgrs :: [Slot]                -- E2: the effect managers and ports in Elm's order (Firmiana.Mono.ManagerTable)
    , iPairs :: MapPairs             -- E2: the class pairs of the managers' cmdMap/subMap clones
    , iMembers :: Map.Map (String, MType) CloneId   -- A3b: the member clones `==`/`compare` call inside containers
    , iDerived :: Set.Set (String, MType)            -- A4b: the exact types whose `compare`/`hash` is derived (mpDerived)
    , iOwn :: Set.Set (String, String)               -- A4b: (member, type id) of the written `eq`/`compare`/`hash` (mpOwnMembers)
    , iView :: Maybe MDef                            -- DOM-b: the view clone of a browser program (Firmiana.Mono.BrowserProgram)
    , iUrl :: (Maybe MDef, Maybe MDef)               -- DOM-d: an application's urlChange and urlRequest clones
    , iUnique :: Map.Map CloneId UniqueClaim        -- HOIST-1: the uniqueness claims (Firmiana.Mono.Hoist, checked by Firmiana.Mono.HoistCheck)
    , iReps :: Erase.Reps                           -- the enumerations and the erased types, for `clsOf`
    , iGuards :: Map.Map CloneId RangeClaim         -- RANGE-3: the loops with a fast loop F (Firmiana.Mono.RangeGuard, checked by RangeGuardCheck)
    , iStrides :: Map.Map CloneId (StrideClaim, MDef)   -- PT-1: the plain tail loops with one, and F (Firmiana.Mono.StrideGuard, StrideGuardCheck)
    , iStrideCopies :: Set.Set CloneId              -- PT-1: the helper functions without a bounds test, called by those only
    , iSlots :: SlotClosures                        -- CLO-RET 2: the closures with an entry that returns slots (Firmiana.Mono.UnboxClosure)
    , iHot :: Set.Set CloneId                       -- GG-1 rule 1: the leaves of the hot loops, written always inline (Firmiana.Mono.LeafInline)
    , iMapped :: Set.Set CloneId                    -- INLINE-1: the functions that String.map calls, written `static inline` (CGen.MapInline)
    }


emit :: String -> CG ()
emit l =
  modify' (\g -> g { gOut = (replicate (2 * gIndent g) ' ' ++ l) : gOut g })


-- CS-3: the lines written since the last one are finished: they are packed. Not inside a body (genBodyWith keeps `gOut` for itself)
settle :: CG ()
settle =
  do  (ls, known) <- gets (\g -> (gOut g, gWords g))
      if null ls then return () else
        case Pieces.pack known (reverse ls) of
          (piece, found) -> modify' (\g -> g { gOut = [], gDone = piece : gDone g, gWords = found })


-- the lines written since the last one stay lines: Firmiana.Mono.CGen.Program replaces some of them at the end
loosely :: CG ()
loosely =
  modify' (\g -> g { gOut = [], gDone = map Pieces.Loose (gOut g) ++ gDone g })


-- every use writes the inside of a C block: its declarations end with it
indented :: CG a -> CG a
indented act =
  do  (names, live, block) <- gets (\g -> (gNames g, gLive g, gBlock g))
      modify' (\g -> g { gIndent = gIndent g + 1, gBlock = Set.empty })
      r <- act
      modify' (\g -> g { gIndent = gIndent g - 1, gNames = names, gLive = live, gBlock = block })
      return r


-- C NAMES OF LOCAL VARIABLES (FIX-samename)
--
-- A `let` in an expression is a declaration in the C block being written, so in C its variable lives on after the `let`: two `let`s of
-- one name next to each other would declare one variable twice, and `T v_x = f(v_x)` would read itself where the program means an outer
-- `x`. The names of the program are not all different: a pattern variable keeps its source name, and Firmiana.Mono.Inline makes a `let` of
-- it. So the C name of a variable is chosen where it is declared: `v_<name>`, or, when that name is declared in the same block already or
-- is the name of a variable still in scope, `v_<name>__2`, `__3`, ... A C name that only hides one nobody can read any more is kept.


-- | the C name of a variable when nothing is in its way (parameters have it always)
localName :: String -> String
localName n = "v_" ++ map (\c -> if isAlphaNum c || c == '_' then c else '_') n


-- | the start of a C function with these parameters
openFunction :: [String] -> CG ()
openFunction ps =
  let names = [ (p, localName p) | p <- ps ]
      cs = Set.fromList (map snd names)
  in modify' (\g -> g { gNames = Map.fromList names, gLive = cs, gBlock = cs })


-- | an expression whose variables are out of scope after it (their declarations stay in the C block)
scoped :: CG a -> CG a
scoped act =
  do  (names, live) <- gets (\g -> (gNames g, gLive g))
      r <- act
      modify' (\g -> g { gNames = names, gLive = live })
      return r


-- | a variable is declared here: its C name
declare :: String -> CG String
declare n =
  do  live <- gets gLive
      block <- gets gBlock
      let taken c = Set.member c block || Set.member c live
          base = localName n
          free k = let c = base ++ "__" ++ show k in if taken c then free (k + 1) else c
          c' = if taken base then free (2 :: Int) else base
      modify' (\g -> g { gNames = Map.insert n c' (gNames g), gLive = Set.insert c' live, gBlock = Set.insert c' block })
      return c'


-- | the C name of a variable in scope
local :: String -> CG String
local n = gets (Map.findWithDefault (localName n) n . gNames)


failWith :: String -> CG String
failWith msg =
  do  w <- gets gWhere
      modify' (\g -> g { gErrors = (msg ++ (if null w then "" else " (in " ++ w ++ ")")) : gErrors g })
      return "0"


fresh :: String -> CG String
fresh base =
  do  n <- gets gTmp
      modify' (\g -> g { gTmp = n + 1 })
      return (base ++ show n)


-- | CS-7: a new function: its temporaries are numbered from 0, whatever was generated before it
restart :: CG ()
restart =
  modify' (\g -> g { gTmp = 0 })


isFunction :: MDef -> Bool
isFunction d = mdKind d == Function


siteMark :: String
siteMark = "/* SITE_MARK */"



-- GENERATED HELPERS: equality, comparison, list append and sorting (STAGE3-PLAN slice 4)
--
-- `==` and `compare` at an exact type that is not a scalar or a string become one C function per type
-- (`fmn_eq_N`, `fmn_cmp_N`), written after all clones; they call each other for the parts of the type (a recursive
-- type calls its own function). `++` on lists is one function per element class, sorts one per (element class, key type).
-- The functions are named when a clone uses them and written in `genHelpers`; their prototypes and the types only
-- they need are put where the line `HELPER_MARK` stands.


data HKey
  = HEq MType
  | HCmp MType
  | HApp Class
  | HFromList Class
  | HShow MType
  | HShowTree MType
  | HVecFromList Class Store   -- V1: a Vector of this element class (and G30 storage) from a list, and back
  | HVecToList Class Store
  | HVecSortCmp Class Store    -- H21d: `a > b` through a user comparison function (closure) on element addresses
  | HVecCmp MType              -- H21: the comparator on element addresses of a Vector sort (FMN_SORT_CMP)
  | HPortEnc MType             -- E2 step 7: a value of an outgoing port to JSON (borrowed; an owned Json value)
  | HPortDec MType             -- E2 step 7: JSON of an incoming port to a value (1, or 0 when the JSON does not fit the type)
  | HPortDecW MType            -- the same as a closure word (the run time's fmn_port_decode)
  | HHash MType                -- A4b: the structural hash of a value of the exact type (fmn_hash_N, uint64_t)
  | HJdEq MType                -- R2c-small 5: `==` of the constant of a decoder (fmn_jd_const), a word of the closure ABI (fmn_jdeq_N, uint8_t)
  | HArrAt                     -- A4b: the element word at an index of an elm/core Array (Elm's Array.get without the check)
  deriving (Eq, Ord)


failUnit :: String -> CG ()
failUnit msg = failWith msg >> return ()


helperMark :: String
helperMark = "/* HELPER_MARK */"


helper :: HKey -> CG String
helper k =
  do  known <- gets (Map.lookup k . gHelpers)
      case known of
        Just n -> return n
        Nothing ->
          do  let n = prefix ++ StableName.helperNumber content
              modify' (\g -> g { gHelpers = Map.insert k n (gHelpers g), gPending = gPending g ++ [(k, n)] })
              return n
  where
    prefix =
      case k of
        HEq _ -> "fmn_eq_"
        HCmp _ -> "fmn_cmp_"
        HApp _ -> "fmn_app_"
        HFromList _ -> "fmn_jafl_"
        HVecFromList _ _ -> "fmn_vfl_"
        HVecToList _ _ -> "fmn_vtl_"
        HVecCmp _ -> "fmn_vcmp_"
        HVecSortCmp _ _ -> "fmn_vsw_"
        HShow _ -> "fmn_show_"
        HShowTree _ -> "fmn_showtree_"
        HPortEnc _ -> "fmn_penc_"
        HPortDec _ -> "fmn_pdec_"
        HPortDecW _ -> "fmn_pdecw_"
        HHash _ -> "fmn_hashh_"
        HJdEq _ -> "fmn_jdeq_"
        HArrAt -> "fmn_arrat_"
    -- with the prefix, all that the key says: the name is made of nothing else (CS-7)
    content =
      case k of
        HEq t -> mtypeText t
        HCmp t -> mtypeText t
        HApp c -> classText c
        HFromList c -> classText c
        HVecFromList c st -> classText c ++ stored st
        HVecToList c st -> classText c ++ stored st
        HVecCmp t -> mtypeText t
        HVecSortCmp c st -> classText c ++ stored st
        HShow t -> mtypeText t
        HShowTree t -> mtypeText t
        HPortEnc t -> mtypeText t
        HPortDec t -> mtypeText t
        HPortDecW t -> mtypeText t
        HHash t -> mtypeText t
        HJdEq t -> mtypeText t
        HArrAt -> ""
    stored st = case st of { Slot -> ""; Narrow s -> " " ++ narrowC s }


-- the object layout / struct type a helper needs: defined at HELPER_MARK unless a clone defines it already
needObj :: [Class] -> CG ()
needObj cs =
  modify' (\g -> g { gExtraObjs = Set.insert cs (gExtraObjs g) })


needClass :: Info -> Class -> CG ()
needClass info c =
  case c of
    CStruct fs -> do { mapM_ (needClass info) fs; modify' (\g -> g { gExtraStructs = Set.insert fs (gExtraStructs g), gExtraObjs = Set.insert [c] (gExtraObjs g) }) }
    _ -> return ()


clsOf :: Info -> MType -> Class
clsOf info = classOfM (iReps info)


-- the constructors of a custom type with the arguments of the exact type put in
ctorsOf :: Info -> String -> [MType] -> Maybe [(String, Int, [MType])]
ctorsOf info n args =
  do  u <- Map.lookup n (iUnions info)
      return [ (c, t, map (substShape args) fs) | (c, t, fs) <- usCtors u ]


isStringT :: MType -> Bool
isStringT t = case t of { TyCon "elm/core:String.String" [] -> True; _ -> False }


-- DOM-b: a browser program (Info's view)
isJustV :: Maybe MDef -> Bool
isJustV = maybe False (const True)
