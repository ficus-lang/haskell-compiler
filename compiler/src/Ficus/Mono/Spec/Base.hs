{-# OPTIONS_GHC -Wall #-}
{-# LANGUAGE PatternGuards #-}
module Ficus.Mono.Spec.Base
  ( typeSizeUpTo
  , typeSizeLimit
  , growthMessage
  , Env
  , CKey(..)
  , Src(..)
  , srcAllLocals
  , S(..)
  , SM
  , SEnv(..)
  , report
  , freshId
  , defNameChars
  , sizedModuleFunction
  , unitLit
  , unsupported
  , readDouble
  , uniqLocal
  , polyValue
  , defArgs
  , defBody
  , Ref(..)
  , unescape
  )
  where


-- Ficus.Mono.Spec: the state of the specializer: environments, clone keys, errors, fresh names and limits.


import Control.Monad.State.Strict (State, gets, modify')
import Data.Char (ord)
import qualified Data.List as List
import qualified Data.Map.Strict as Map
import qualified Data.Sequence as Seq
import qualified Data.Set as Set
import qualified AST.Canonical as Can
import qualified AST.Prim.Name as N
import Ficus.Mono.Class
import Ficus.Mono.Ir
import Ficus.Mono.Effects (Direction, Manager(..))
import Ficus.Mono.Erase (Reps)
import qualified Ficus.Mono.Sized as Sized
import Ficus.Mono.Marks (Marks)
import Ficus.Mono.Spec.Growth (Growth)
import qualified Reporting.Annotation as A
import Type.Dump (Ctx(..), canonVars, defKeyOf, regionText)
import Type.Readout



-- THE LIMITS (STAGE3-DESIGN (f)): the growth of one type here, the count of growing instances in Spec.Growth

-- the number of nodes of a type, counted up to a cap (a type that doubles at each step is a shared tree: counting it all would never end)
typeSizeUpTo :: Int -> MType -> Int
typeSizeUpTo cap t = max 0 (cap - go cap t)
  where
    -- the budget left after visiting t
    go budget x
      | budget <= 0 = 0
      | otherwise =
          let b = budget - 1
              kids = case x of
                TyCon _ as -> as
                TyFun a r -> [a, r]
                TyRecord fs -> map snd fs
                TyTuple xs -> xs
                TyUnit -> []
          in foldl go b kids


-- the size of an exact type that stops a specialization: the growth through `(x, x)` doubles the size at each instance
typeSizeLimit :: Int
typeSizeLimit = 4000


growthMessage :: String -> String
growthMessage did =
  "cannot specialize `" ++ did ++ "`: the exact type of its `comparable` or `==` argument grows without end (a type of more than "
  ++ show typeSizeLimit ++ " parts was needed). It is called at types that keep growing: a polymorphic recursion through a `comparable` or "
  ++ "`==` variable (give the function a fixed type or hide the growth in a custom type)."



-- STATE


type Env = Map.Map String KeyPart


data CKey = CKey String (Maybe CloneId) Key
  deriving (Eq, Ord)


data Src =
  Src
    { srcCtx :: Ctx
    , srcDef :: Can.Def
    , srcOuter :: Env
    , srcLocals :: Map.Map String Src
    , srcOwner :: Maybe CloneId
    , srcMembers :: Map.Map String Ref     -- (ATTACH A2) the members that the names of the constraints stand for, inherited by local definitions
    , srcGroup :: [(String, Can.Def)]      -- the local functions of the `let` that `srcDef` is in (id, definition): `srcAllLocals`
    }


-- | the local definitions that the body of `src` sees: those around its `let`, and the local functions of the `let` itself. Built
-- when asked for (T5-A7), so that no map holds itself.
srcAllLocals :: Src -> Map.Map String Src
srcAllLocals src =
  Map.union (Map.fromList [ (did, src { srcDef = d }) | (did, d) <- srcGroup src ]) (srcLocals src)


data S =
  S
    { sNext :: Int
    , sClones :: Map.Map CKey CloneId
    , sGrowth :: Growth                           -- (SPEC-64) the chains of requests and the growing instances
    , sQueue :: Seq.Seq (CloneId, CKey, Src)
    , sDone :: Map.Map CloneId MDef
    , sErrors :: [String]
    , sMarks :: Marks
    , sTops :: Map.Map String Src
    , sEnums :: Reps                              -- the enumerations, and the erased types (ERASE-1)
    , sHoist :: Set.Set (String, Int)                   -- local polymorphic values whose let body is being specialized
    , sHoisted :: Map.Map (String, Int) (Set.Set Int)    -- their clones that the body uses (evaluated once at the binding)
    , sNames :: Set.Set (String, Int)                   -- (DESTRUCT-poly) those of `sHoist` that a let pattern binds: their clones are not generated
    , sHeld :: Set.Set CloneId                    -- (DESTRUCT-poly) such clones: the `case` of the let binds their values
    , sPvClass :: Map.Map String Class            -- the class of the variable that holds such a clone's value
    , sVector :: Bool                             -- the program has the overlay's built-in `Vector` (V1): its functions are intrinsics
    , sUnions :: Map.Map String UnionShape        -- (ATTACH A3) every custom type, for `holdsMember`
    , sManagers :: Map.Map String Manager         -- (E1 step 2) the effect modules of the program, by home
    , sLeafHomes :: Set.Set String                -- the managers whose `command` or `subscription` the program uses
    , sMapPairs :: Set.Set (Direction, Class, Class)   -- the (direction, a, b) class pairs of the program's `Cmd.map`/`Sub.map`
    , sAppMsg :: Maybe Class                      -- the class of the program's `msg` (set by `specWorker`)
    , sWorkerFields :: Maybe (SEnv, Can.Expr, Can.Expr, [(String, Can.Expr)])   -- (E1 step 3) `update` and `subscriptions` of the worker, cloned by `workerPhase`; (DOM-b) a browser program's `view`
    , sPorts :: Map.Map String Bool               -- (E2 step 7) the ports of the program (`Module.name`, outgoing?)
    , sMemberTable :: Map.Map (String, MType) CloneId   -- (A3b) the member clones the structural ==/compare helpers call
    , sDerived :: Set.Set (String, MType)         -- (A4b) the exact types whose derived `compare`/`hash` the C helpers generate
    , sWalked :: Set.Set (String, MType)          -- (A4b, A3b review A3) the (member, type) whose parts were walked once
    , sDerivedPath :: [MType]                     -- (A4bf, review M1) the nested `derivedAt` calls, innermost first (the bound)
    , sKernelValues :: Map.Map (String, Key, [Class], Class) CloneId   -- (COMPAT-1) the one wrapper of a kernel function used as a value
    }


type SM a = State S a


data SEnv =
  SEnv
    { seCtx :: Ctx
    , seEnv :: Env
    , seLocals :: Map.Map String Src
    , seClone :: CloneId
    , seDid :: String        -- the id of the definition being specialized
    , seMembers :: Map.Map String Ref     -- (ATTACH A2) see srcMembers
    }


report :: String -> SM ()
report msg =
  modify' (\s -> if msg `elem` sErrors s then s else s { sErrors = msg : sErrors s })


freshId :: SM CloneId
freshId =
  do  n <- gets sNext
      modify' (\s -> s { sNext = n + 1 })
      return (CloneId n)


defNameChars :: Can.Def -> String
defNameChars d =
  case d of
    Can.Def (A.At _ n) _ _ -> N.toChars n
    Can.TypedDef (A.At _ n) _ _ _ _ -> N.toChars n


-- (SIZED) `author/project:Int8.toInt`: the name and the type, when the module is the overlay's
sizedModuleFunction :: Map.Map String UnionShape -> String -> Maybe (String, Sized.Sized)
sizedModuleFunction unions cid =
  case [ (n, sz) | sz <- Sized.allSized, Just n <- [List.stripPrefix ("author/project:" ++ Sized.typeName sz ++ ".") cid], Just _ <- [Sized.sizedEnabled unions (Sized.typeId sz)] ] of
    r : _ -> Just r
    [] -> Nothing


-- EXPRESSIONS


unitLit :: MExpr
unitLit = MExpr CUnit (MLit LUnit)


unsupported :: String -> A.Region -> SM MExpr
unsupported what region =
  do  report (what ++ " is not supported yet at " ++ regionText region)
      return unitLit


readDouble :: String -> Double
readDouble s =
  case reads (fixup s) of
    (x, "") : _ -> x
    _ -> 0
  where
    fixup str = case str of { '.' : _ -> '0' : str; _ -> str }


-- the C name of a let bound value: its source name and the position of its definition (`n@15:9`), so that two lets of the same
-- name in one function (siblings, as in a list of `let n = .. in ..`) do not declare one variable twice
uniqLocal :: String -> String -> String
uniqLocal name did =
  case break (== '@') did of
    (_, '@' : pos) -> name ++ "@" ++ pos
    _ -> name


-- a local value with variables of its own (`let e = []` generalized): a lifted clone of no arguments per key,
-- evaluated at each use (a pure value, so the same result)
polyValue :: Ctx -> Env -> Can.Def -> Bool
polyValue ctx env d =
  null (defArgs d) &&
  case Map.lookup (defKeyOf d) (_defs (_typed ctx)) of
    Just sch -> not (null [ () | (n, _) <- canonVars sch, not (Map.member n env) ])
    Nothing -> False


defArgs :: Can.Def -> [Can.Pattern]
defArgs d =
  case d of
    Can.Def _ ps _ -> ps
    Can.TypedDef _ _ tps _ _ -> map fst tps


defBody :: Can.Def -> Can.Expr
defBody d =
  case d of
    Can.Def _ _ b -> b
    Can.TypedDef _ _ _ b _ -> b


-- what a name refers to
data Ref
  = RKernel String Key Int
  | RClone CloneId Int Bool            -- clone, arity, is a value
  | RLocal String                      -- parameter or local value
  | RCtor String Int Int               -- constructor name, tag, number of arguments
  | RErased                            -- ERASE-1: the constructor of an erased type: a function of one argument that gives its argument
  | RRec [String]                      -- the constructor function of a record alias: the field names in argument order
  | RLit MLit                          -- (A5c) a member that is a literal (`zero` of Int and Float)
  | RNone


-- Elm.String holds a string literal as JavaScript source text: `\u0022` for a quote, `\u005C` for a backslash,
-- `\u000A` for a newline, surrogate pairs for code points above 0xFFFF. This gives the characters themselves.
unescape :: String -> String
unescape str =
  case str of
    '\\' : 'u' : a : b : c : d : rest | all isHex [a, b, c, d] ->
      let hi = hexValue [a, b, c, d]
      in case rest of
           -- Elm 0.19.3 writes the literal \u{FFFF} as the pair D7FF DFFF (its surrogate arithmetic is off by one at 0xFFFF):
           -- that is the one code point U+FFFF (reported, the JS output of the lexer is not changed)
           '\\' : 'u' : 'D' : 'F' : 'F' : 'F' : rest2 | hi == 0xD7FF -> '\xFFFF' : unescape rest2
           '\\' : 'u' : e : f : g : h : rest2
             | hi >= 0xD800 && hi < 0xDC00, all isHex [e, f, g, h], lo <- hexValue [e, f, g, h], lo >= 0xDC00 && lo < 0xE000 ->
                 toEnum (0x10000 + (hi - 0xD800) * 0x400 + (lo - 0xDC00)) : unescape rest2
           _ -> toEnum hi : unescape rest
    '\\' : 'n' : rest -> '\n' : unescape rest
    '\\' : 'r' : rest -> '\r' : unescape rest
    '\\' : 't' : rest -> '\t' : unescape rest
    '\\' : c : rest | c `elem` "\\\"'" -> c : unescape rest
    c : rest -> c : unescape rest
    [] -> []
  where
    isHex c = c `elem` "0123456789abcdefABCDEF"
    hexValue = foldl (\acc c -> acc * 16 + digit c) 0
    digit c
      | c >= '0' && c <= '9' = ord c - 48
      | c >= 'a' && c <= 'f' = ord c - 87
      | otherwise = ord c - 55
