{-# OPTIONS_GHC -Wall #-}
{-# LANGUAGE PatternGuards #-}
module Ficus.Mono.CGen.Base
  ( G(..)
  , CG
  , Info(..)
  , emit
  , indented
  , failWith
  , fresh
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


-- Ficus.Mono.CGen: State, the per program Info, line output, errors, fresh names and the helper registry.


import Control.Monad.State.Strict (State, gets, modify')
import qualified Data.Map.Strict as Map
import qualified Data.Set as Set
import Ficus.Mono.VecStore (Store(..))
import Ficus.Mono.ManagerTable (Slot(..), MapPairs(..))
import Ficus.Mono.Class
import Ficus.Mono.RowShape (substShape)
import Ficus.Mono.Ir
import Ficus.Mono.Spec (classOfM)
import qualified Ficus.Mono.Sized as Sized
import Ficus.Mono.Tail (Jumps)



-- STATE


data G =
  G
    { gOut :: [String]               -- reversed
    , gIndent :: Int
    , gTmp :: Int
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
    , gNullary :: Set.Set Int          -- tags whose static nullary object (fic_nulN) is used
    , gRc :: Bool                      -- the program has counts (--rc): the generated code owns, dups and drops (STAGE4-PLAN)
    , gStrings :: Map.Map String Int   -- the static string literals, by text
    , gVecDescs :: Set.Set [Class]     -- V1: the struct classes with references that are elements of a Vector (a static descriptor each)
    , gSite :: String                  -- V1: the Elm name of the definition being generated (the FIC_WARN_COPY line names it)
    , gSiteTab :: [String]             -- allocation site counters (FICUS_ALLOC_SITES=1): the labels, reversed
    , gSiteN :: Int
    , gWhat :: String                  -- the label of the next allocation (set by the caller of allocObj, cleared by allocObjAt)
    , gSwitch :: Bool                  -- CASE-sw: a case was written as switch (tag): the program gets CaseSwitch.gccPragma
    , gUniq :: Set.Set String          -- HOIST-1: the locals of the clone being generated that are known unique (its claim's ucNames)
    , gDispatch :: Maybe (String, String)   -- HOIST-1: a loop's test of its vectors and the call of its unique clone (ucDispatch)
    , gFast :: Bool                    -- RANGE-3: the fast loop F is being generated: -DFIC_CHECK tests the index of its writes
    , gJumps :: Jumps                  -- the self tail calls of the body being generated that have no jump yet (Ficus.Mono.Tail)
    , gMt :: Bool                      -- T1c-2: an MT program (Ficus.Mono.MtSelect): the MT text of the runtime and of the count tests
    }


type CG a = State G a


data Info =
  Info
    { iClones :: Map.Map CloneId MDef
    , iCaptured :: Map.Map CloneId [(String, Class)]
    , iUnions :: Map.Map String UnionShape
    , iObjs :: Set.Set [Class]       -- the object layouts and struct types the clones define
    , iStructs :: Set.Set [Class]
    , iMgrs :: [Slot]                -- E2: the effect managers and ports in Elm's order (Ficus.Mono.ManagerTable)
    , iPairs :: MapPairs             -- E2: the class pairs of the managers' cmdMap/subMap clones
    , iMembers :: Map.Map (String, MType) CloneId   -- A3b: the member clones `==`/`compare` call inside containers
    , iDerived :: Set.Set (String, MType)            -- A4b: the exact types whose `compare`/`hash` is derived (mpDerived)
    , iOwn :: Set.Set (String, String)               -- A4b: (member, type id) of the written `eq`/`compare`/`hash` (mpOwnMembers)
    , iView :: Maybe MDef                            -- DOM-b: the view clone of a browser program (Ficus.Mono.BrowserProgram)
    , iUrl :: (Maybe MDef, Maybe MDef)               -- DOM-d: an application's urlChange and urlRequest clones
    , iUnique :: Map.Map CloneId UniqueClaim        -- HOIST-1: the uniqueness claims (Ficus.Mono.Hoist, checked by Ficus.Mono.HoistCheck)
    , iGuards :: Map.Map CloneId RangeClaim         -- RANGE-3: the loops with a fast loop F (Ficus.Mono.RangeGuard, checked by RangeGuardCheck)
    }


emit :: String -> CG ()
emit l =
  modify' (\g -> g { gOut = (replicate (2 * gIndent g) ' ' ++ l) : gOut g })


indented :: CG a -> CG a
indented act =
  do  modify' (\g -> g { gIndent = gIndent g + 1 })
      r <- act
      modify' (\g -> g { gIndent = gIndent g - 1 })
      return r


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


isFunction :: MDef -> Bool
isFunction d = mdKind d == Function


siteMark :: String
siteMark = "/* SITE_MARK */"



-- GENERATED HELPERS: equality, comparison, list append and sorting (STAGE3-PLAN slice 4)
--
-- `==` and `compare` at an exact type that is not a scalar or a string become one C function per type
-- (`fic_eq_N`, `fic_cmp_N`), written after all clones; they call each other for the parts of the type (a recursive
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
  | HVecCmp MType              -- H21: the comparator on element addresses of a Vector sort (FIC_SORT_CMP)
  | HPortEnc MType             -- E2 step 7: a value of an outgoing port to JSON (borrowed; an owned Json value)
  | HPortDec MType             -- E2 step 7: JSON of an incoming port to a value (1, or 0 when the JSON does not fit the type)
  | HPortDecW MType            -- the same as a closure word (the run time's fic_port_decode)
  | HHash MType                -- A4b: the structural hash of a value of the exact type (fic_hash_N, uint64_t)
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
          do  i <- gets (Map.size . gHelpers)
              let n = prefix ++ show i
              modify' (\g -> g { gHelpers = Map.insert k n (gHelpers g), gPending = gPending g ++ [(k, n)] })
              return n
  where
    prefix =
      case k of
        HEq _ -> "fic_eq_"
        HCmp _ -> "fic_cmp_"
        HApp _ -> "fic_app_"
        HFromList _ -> "fic_jafl_"
        HVecFromList _ _ -> "fic_vfl_"
        HVecToList _ _ -> "fic_vtl_"
        HVecCmp _ -> "fic_vcmp_"
        HVecSortCmp _ _ -> "fic_vsw_"
        HShow _ -> "fic_show_"
        HShowTree _ -> "fic_showtree_"
        HPortEnc _ -> "fic_penc_"
        HPortDec _ -> "fic_pdec_"
        HPortDecW _ -> "fic_pdecw_"
        HHash _ -> "fic_hashh_"
        HArrAt -> "fic_arrat_"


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
clsOf info = classOfM (Map.union (Sized.sizedEnums (iUnions info)) (Map.map usEnum (iUnions info)))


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
