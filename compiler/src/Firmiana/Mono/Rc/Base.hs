{-# OPTIONS_GHC -Wall #-}
{-# LANGUAGE PatternGuards #-}
module Firmiana.Mono.Rc.Base
  ( Env
  , Live
  , RS(..)
  , RM
  , Ctx(..)
  , failRc
  , fresh
  , fvOf
  , fvNames
  , neededAfter
  , consumedAfter
  , closureValue
  , Use(..)
  , useOf
  , staticValue
  , staticFn
  , isView
  , isAtom
  , aliasLetOn
  , stealOn
  , lateOn
  , takeOn
  , specOn
  , reuseOn
  , leafRange
  )
  where


-- Firmiana.Mono.Rc: the state and context of the pass, uses of variables and the switches.


import Control.Monad.State.Strict (State, gets, modify')
import qualified Data.Map.Strict as Map
import qualified Data.Set as Set
import Firmiana.Mono.Borrow
import Firmiana.Mono.Class
import Firmiana.Mono.Free
import Firmiana.Mono.Ir
import Firmiana.Mono.Layout (nptrOf)
import Firmiana.Mono.LeafSplit (SplitFacts(..))
import Firmiana.Mono.Reuse
import Firmiana.Mono.ReuseTree (tempName)
import System.Environment (lookupEnv)
import System.IO.Unsafe (unsafePerformIO)



type Env = Map.Map String Class          -- the owned variables of a reference class that are in scope
type Live = Set.Set String               -- the variables the rest of the computation (after the expression) uses


data RS =
  RS
    { rsN :: Int                             -- the counter of `fresh`, from 0 in each clone (CS-7)
    , rsErrors :: [String]
    , rsWhere :: String
    , rsClone :: CloneId
    , rsSplitN :: Int                        -- E1p: the counter of the split variables (`_sp<N>_<field>`), apart from `fresh`
    , rsSplits :: [(CloneId, String)]        -- E1p: one entry per split, for FIRMIANA_SPLIT_STATS
    }


type RM a = State RS a


data Ctx =
  Ctx
    { cClones :: Map.Map CloneId MDef
    , cCaps :: Map.Map CloneId [(String, Class)]
    , cOwn :: OwnCtx                         -- the question "which variables does this expression consume?" (Firmiana.Mono.Borrow)
    , cViews :: Map.Map String String        -- a pattern variable that is only a view into its scrutinee, and the owned variable that keeps it alive
    , cLate :: Map.Map String Cell           -- S6: the owned scrutinee variables whose drop becomes a drop specialization where they die (`lateSpec`)
    , cDeferred :: Set.Set String            -- S6: the pattern variables of those scrutinees: views that do not keep the scrutinee alive
    , cTwinCaps :: Set.Set String            -- E1p: the owned captured variables of a twin (never split, v1)
    , cFacts :: SplitFacts                   -- E1p: what the split analysis (Firmiana.Mono.LeafSplit) needs of the program
    , cSplit :: Bool                         -- E1p: is the leaf split on (`leafSplitOn`)
    , cConds :: [(MExpr, MExpr)]             -- VEC-REC: the conditions that are true here, each with its whole branch (Firmiana.Mono.Rc.TakeSet)
    }


failRc :: String -> RM ()
failRc msg =
  modify' (\s -> s { rsErrors = (msg ++ " (in " ++ rsWhere s ++ ")") : rsErrors s })


fresh :: RM String
fresh =
  do  n <- gets rsN
      modify' (\s -> s { rsN = n + 1 })
      return (tempName n)


fvOf :: Ctx -> MExpr -> Map.Map String Class
fvOf ctx = freeVars (cCaps ctx)


-- | the variables an expression needs: the ones it names, and the owned variable behind every view it names
fvNames :: Ctx -> MExpr -> Set.Set String
fvNames ctx e =
  let names = Map.keysSet (fvOf ctx e)
  in Set.union names (Set.fromList [ r | n <- Set.toList names, not (Set.member n (cDeferred ctx)), Just r <- [Map.lookup n (cViews ctx)] ])


-- | what has to stay alive for an expression that is evaluated later: `fvNames`, and the late scrutinee behind every deferred pattern
-- variable that it names. What is evaluated before it may look at such a scrutinee through a view of a view (`case t of Large array ->`
-- with `Array.get i array` inlined: its tail is a view of `array`, which is one of `t`), and would take its last use; its drop is
-- specialized at the start of `e` instead, where the deferred variables get their counts (COMPAT-FIX2, case 5)
neededAfter :: Ctx -> MExpr -> Set.Set String
neededAfter ctx e =
  Set.union (fvNames ctx e)
            (Set.fromList [ r | n <- Map.keys (fvOf ctx e), Set.member n (cDeferred ctx), Just r <- [Map.lookup n (cViews ctx)], Map.member r (cLate ctx) ])


-- | the owned variables that are still owned after something that needed `live`
consumedAfter :: Env -> Live -> Env
consumedAfter env live = Map.filterWithKey (\n _ -> Set.member n live) env


-- | a function used as a value: a static closure when it captures nothing; otherwise the closure object takes a count on each
-- captured reference (the variable is moved into it when this is its last use)
closureValue :: Ctx -> Env -> Live -> MExpr -> CloneId -> MExpr
closureValue ctx env live e c =
  let caps = [ (n, cc) | (n, cc) <- Map.findWithDefault [] c (cCaps ctx), refClass cc ]
      dups = [ (n, cc) | (n, cc) <- caps, not (Map.member n env) || Set.member n live ]
  in
  if null (Map.findWithDefault [] c (cCaps ctx))
    then MExpr (mRep e) (MOwn e)
    else if null dups then e else MExpr (mRep e) (MDup dups e)


-- THE CALLS

-- | how a callee treats an argument
data Use
  = UScalar                  -- not a reference: no counts
  | UOwn                     -- consumed by the callee
  | UBorrow                  -- only read by the callee: the caller keeps its count and drops it after the call when it is dead
  | UStatic                  -- a static object (string literal, constructor without fields): read as it is, no counts
  deriving (Eq)


useOf :: Ctx -> Char -> MExpr -> Use
useOf ctx letter a
  | not (refClass (mRep a)) = UScalar
  | letter == 'o' = UOwn
  | staticValue ctx a = UStatic
  | otherwise = UBorrow


-- | something that needs no count to be read: a literal string, a constructor without fields, the value of a top level definition
staticValue :: Ctx -> MExpr -> Bool
staticValue ctx x =
  case mNode x of
    MLit (LString _) -> True
    MCtor _ _ _ -> True
    MGlobal c -> maybe False ((== Value) . mdKind) (Map.lookup c (cClones ctx))
    _ -> False


-- | RT-PERF1: the function argument of String.map that captures nothing: a static closure, or no closure at all when the generator calls the
-- function directly (Firmiana.Mono.CGen.KnownFn). It is passed as it is; other borrowed functions are still made owned and dropped
staticFn :: Ctx -> String -> MExpr -> Bool
staticFn ctx name x =
  case mNode x of
    MGlobal c -> name == "elm/core:String.map" && null (Map.findWithDefault [] c (cCaps ctx))
    _ -> False


-- | a variable, or a field of a variable: it can be passed to a borrowed position as it is
isView :: Ctx -> MExpr -> Bool
isView ctx a = case viewRoot a of { Just _ -> viewExpr (cClones ctx) a; Nothing -> False }


isAtom :: MExpr -> Bool
isAtom a = case mNode a of { MLocal _ -> True; MLit _ -> True; MKernel _ _ -> True; _ -> False }


{-# NOINLINE aliasLetOn #-}
-- | S7 part 3: the alias of a dying owned scrutinee becomes the owner (`rcCase`); off with `FIRMIANA_NO_ALIAS_LET=1`
aliasLetOn :: Bool
aliasLetOn = unsafePerformIO (fmap (/= Just "1") (lookupEnv "FIRMIANA_NO_ALIAS_LET"))


{-# NOINLINE stealOn #-}
stealOn :: Bool
stealOn = unsafePerformIO (fmap (/= Just "1") (lookupEnv "FIRMIANA_NO_STEAL"))


{-# NOINLINE lateOn #-}
lateOn :: Bool
lateOn = unsafePerformIO (fmap (/= Just "1") (lookupEnv "FIRMIANA_NO_LATE_SPEC"))


{-# NOINLINE takeOn #-}
takeOn :: Bool
takeOn = unsafePerformIO (fmap (/= Just "1") (lookupEnv "FIRMIANA_NO_TAKE"))


-- the S4 switches (experiments and the fault tests: the default is on, as the pass is meant to be used)
{-# NOINLINE specOn #-}
specOn :: Bool
specOn = unsafePerformIO (fmap (/= Just "1") (lookupEnv "FIRMIANA_NO_SPEC"))


{-# NOINLINE reuseOn #-}
reuseOn :: Bool
reuseOn = unsafePerformIO (fmap (/= Just "1") (lookupEnv "FIRMIANA_NO_REUSE"))


-- | the indices (among the reference leaves of a struct with these fields) of the leaves of field i
leafRange :: [Class] -> Int -> [Int]
leafRange fs i =
  let before = nptrOf (take i fs)
  in [before .. before + nptrOf [fs !! i] - 1]
