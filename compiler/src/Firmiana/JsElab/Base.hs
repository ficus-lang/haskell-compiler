{-# OPTIONS_GHC -Wall #-}
{-# LANGUAGE PatternGuards #-}
module Firmiana.JsElab.Base
  ( Result(..)
  , Env(..)
  , Unions
  , St(..)
  , M
  , request
  , freshHidden
  , isVar
  , fresh
  , unresolved
  , refuse
  , counted
  , varExpr
  , varMembers
  , basics
  , dummy
  , firstArg
  , fromChars
  )
  where


-- Firmiana.JsElab: the state of the elaboration, refusals, fresh names, requests and small expression builders.


import Control.Monad.State.Strict (State, get, put, modify')
import qualified Data.Map as Map
import qualified Data.Set as Set
import qualified AST.BitOps as BitOps
import qualified AST.Canonical as Can
import qualified AST.Prim.Name as N
import qualified Elm.ModuleName as ModuleName
import qualified Firmiana.JsEqCheck as EqCheck
import qualified Reporting.Annotation as A
import qualified String as S
import qualified Type.Readout as R
import qualified Type.Recorder.Key as Key

import Firmiana.JsElab.Needs (Needs, Surveyed, Walk)
import qualified Firmiana.JsElab.Needs as Needs



-- ELABORATE


data Result =
  Result
    { _module :: Can.Module      -- ^ the module to optimize for JavaScript
    , _customUses :: Int         -- ^ uses at a custom type that were elaborated
    , _unresolved :: Bool        -- ^ a use at a custom type that was not (the `$customOperators` marker stays)
    , _refusals :: [String]      -- ^ constrained calls that were not elaborated
    , _inferred :: [N.Name]      -- ^ (JS-d3, rule 5) the inferred constrained top level definitions given hidden parameters
    , _facts :: [EqCheck.Fact]   -- ^ (JS-d3, scope 5) the facts of the `eq` check
    }


data Env =
  Env
    { _home :: ModuleName.Canonical
    , _table :: Map.Map String (Map.Map N.Name (Maybe Can.Annotation))
    , _annotations :: Map.Map N.Name Can.Annotation
    , _typed :: R.Typed
    , _locals :: Map.Map N.Name (Maybe R.TType)    -- ^ the scheme of a let definition (Nothing: a monomorphic name)
    , _dicts :: Map.Map (String, String) N.Name    -- ^ (rule 2) the hidden parameters of the enclosing definition, by type variable and member
    , _subst :: R.Subst                            -- ^ (risk 2) the instance of the let definitions being elaborated at one type
    , _where :: String                             -- ^ (JS-d3) the top level definition being elaborated, for a refusal
    , _unions :: Unions                            -- ^ (JS-d3) the custom types the module can see, for `==` (scope 5)
    , _topVars :: Map.Map String String            -- ^ (JS-d3) the variables of the top level definition: unique name to its name in the scheme
    , _letIds :: Map.Map N.Name String             -- ^ (JS-d3) the let definitions in scope, by name: their ids in the facts
    , _letVars :: Map.Map String String            -- ^ (JS-d3) the variables the let definitions in scope are generalized over: their ids
    , _encl :: String                              -- ^ (JS-d3) the id of the top level definition (`pkg:Module.name`)
    -- (LET-TIME, Firmiana.JsElab.LetChoice)
    , _walk :: Walk                                -- ^ how the walk treats a let definition
    , _inCopies :: Bool                            -- ^ in the scope of a copied let definition
    , _allLocals :: Map.Map N.Name (Maybe R.TType) -- ^ _locals and _letVars as they were if no let definition was copied
    , _allLetVars :: Map.Map String String
    , _generalizedBy :: Map.Map String (Set.Set N.Name)          -- ^ the let definitions in scope that are generalized over a variable
    , _relevant :: Map.Map Key.DefKey (Set.Set String)           -- ^ the variables in the types of a let definition and its scope
    }


-- | (JS-d3) the custom types a module can see: type id to its variables and the argument types of its constructors
type Unions =
  Map.Map String ([String], [[Can.Type]])


data St =
  St
    { _fresh :: !Int
    , _uses :: !Int
    , _bad :: !Bool
    , _refused :: [String]
    , _hoisted :: Map.Map String (N.Name, Can.Expr)  -- ^ (rule 3) the constant closures, by their text
    , _trace :: [String]                             -- ^ (risk 1) the choices of memberAt, last first
    , _troubles :: !Int                              -- ^ (JS-d3) unresolved uses and refusals so far (a let tried at its instances)
    , _inferredDone :: [N.Name]                      -- ^ (JS-d3) the inferred definitions given hidden parameters
    , _requests :: [(String, String, Maybe R.TType)] -- ^ (JS-d3) members not found at a variable: unique name, member, member type
    , _eqFacts :: [EqCheck.Fact]                     -- ^ (JS-d3, scope 5) the facts of the `eq` check
    , _needs :: !Needs                               -- ^ (LET-TIME) what the walk so far needs to be without trouble
    , _surveyed :: Surveyed                          -- ^ (LET-TIME) the choices of the let definitions surveyed so far
    }


type M = State St


-- (JS-d3) a member not found at a variable: asked for (elabTop maps the requirements of an inferred scheme with it)
request :: String -> R.TType -> Maybe R.TType -> M ()
request member subject memberType =
  case R.strip subject of
    R.TVar n _ _ -> modify' (\st -> st { _requests = (n, member, memberType) : _requests st })
    _ -> return ()


freshHidden :: M N.Name
freshHidden =
  do  st <- get
      put st { _fresh = _fresh st + 1 }
      return (fromChars ("jsd$h" ++ show (_fresh st)))


isVar :: Can.Expr_ -> Bool
isVar expr =
  case expr of
    Can.VarLocal _ -> True
    Can.VarTopLevel _ _ -> True
    Can.VarForeign _ _ _ -> True
    Can.VarOperator _ _ _ _ -> True
    _ -> False


fresh :: M N.Name
fresh =
  do  st <- get
      put st { _fresh = _fresh st + 1 }
      return (fromChars ("jsd$" ++ show (_fresh st)))


unresolved :: M ()
unresolved =
  modify' (\st -> st { _bad = True, _troubles = _troubles st + 1, _needs = Needs.never })


refuse :: String -> M ()
refuse text =
  modify' (\st -> st { _refused = text : _refused st, _troubles = _troubles st + 1, _needs = Needs.never })


counted :: M ()
counted =
  modify' (\st -> st { _uses = _uses st + 1 })


varExpr :: Env -> A.Region -> ModuleName.Canonical -> N.Name -> Can.Expr_
varExpr env _ home name =
  if home == _home env then Can.VarTopLevel home name else Can.VarForeign home name dummy


varMembers :: [(R.Kind, [String])]
varMembers =
  [ (R.KNumber, ["add", "sub", "mul", "pow", "neg", "abs", "compare", "eq", "zero", "fromInt"] ++ BitOps.memberNames)     -- BITOPS: an `Int` literal
  , (R.KComparable, ["compare", "eq"]), (R.KCompAppend, ["compare", "eq", "append"]), (R.KAppendable, ["append", "eq"]) ]


basics :: String -> Can.Expr_
basics name =
  Can.VarForeign ModuleName.basics (fromChars name) dummy


dummy :: Can.Annotation
dummy =
  Can.Forall Map.empty Can.TUnit


firstArg :: R.TType -> Maybe R.TType
firstArg t =
  case R.strip t of
    R.TFun a _ -> Just a
    _ -> Nothing



-- HELPERS


fromChars :: String -> N.Name
fromChars =
  N.fromString . S.fromChars
