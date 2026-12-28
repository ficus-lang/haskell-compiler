{-# OPTIONS_GHC -Wall #-}
{-# LANGUAGE PatternGuards #-}
module Firmiana.Mono.Spec.DestructPoly
  ( Rewrite(..)
  , rewrite
  , Instance(..)
  , Group(..)
  , groups
  , without
  , atUses
  )
  where


-- Firmiana.Mono.Spec (DESTRUCT-poly): a destructuring let whose names are polymorphic, as ordinary polymorphic lets.
--
--     ( xs, _ ) = ( [ 1, 2 ], n )         -- xs : List number
--     g x = x :: xs
--
-- Elm generalizes the names that a let pattern binds, like definitions.  When such a name has a variable that is dead in the
-- clone being specialized (the clone's key does not name it), the let means
--
--     _d = ( [ 1, 2 ], n )                -- the whole value, with the type of the pattern
--     xs = case _d of ( _x, _ ) -> _x     -- one definition per name, with the type that the name has in the pattern
--     g x = x :: xs
--
-- and `xs` is a polymorphic local value: every use (also in a local function, which has an environment of its own, or on the
-- right hand side of another let) asks for the instance it needs, as for a written `xs = [ 1, 2 ]` (Spec.Expr specLet, `_pvK`).
--
-- The definitions are not generated as they stand: that would evaluate the right hand side once per instance of `_d` and add
-- a function per name.  When the uses are known, `groups` puts the instances that agree on their common variables together, and
-- the let becomes one `case` per group, that binds the instances of its names (Spec.Expr specDestructPoly):
--
--     case ( [ 1, 2 ], n ) of ( _pv7, _ ) -> ..
--
-- So the right hand side is evaluated once per type that its names are used at (decision rev 779), and at least once.
--
-- Before, the instances were read off the uses in the let's own body (NUMLET, COMPAT-fix1, INTEG-13): a use in a local function has an
-- instance in that function's variables, which could not be read there, and the name was bound at the default type and read
-- at the real one (wrong output, a segfault, C that gcc refuses or a rejection).
--
-- Not rewritten: a pattern without such a name (its names have one type here), and the call of one of four kernel functions written in a
-- package (`( row, col ) = Elm.Kernel.Parser.findSubString ..`): its type is free in the source, but it has one representation
-- (Spec.KernelResult).


import qualified Data.List as List
import qualified Data.Map.Strict as Map
import qualified Data.Set as Set
import qualified AST.Canonical as Can
import qualified AST.Prim.Name as N
import qualified Parse.Primitives as P
import qualified String
import qualified Reporting.Annotation as A
import Firmiana.Mono.Determined (subExprs, typeVarNames)
import Firmiana.Mono.Marks (Marks)
import Firmiana.Mono.Spec.Base (Env, SEnv(..))
import Firmiana.Mono.Spec.KernelResult (isFixedCall)
import Firmiana.Mono.Class (Class(..), KeyPart)
import Firmiana.Mono.Ir (MPat(..), MPatNode(..))
import Type.Dump (Ctx(..), canonVars, defIdOf, destructKey, destructName)
import Type.Readout
import Type.Recorder (Key)
import qualified Type.Recorder as Recorder


data Rewrite =
  Rewrite
    { _ctx :: Ctx                        -- with the types of the new nodes and the schemes of the new definitions
    , _whole :: Can.Def                  -- `_d = rhs`
    , _names :: [Can.Def]                -- the polymorphic names that the body uses: `xs = case _d of ( _x, _ ) -> _x`
    , _own :: Map.Map N.Name [String]    -- their variables that the key of an instance names, in its order (Spec.Keys keyFor)
    , _poly :: Set.Set N.Name            -- every polymorphic name of the pattern, used or not
    , _mono :: Set.Set N.Name            -- the other names: they have one type here
    , _marks :: Marks -> Marks           -- the marks of `_d` (Type.Dump) for the variables of the names
    }


rewrite :: SEnv -> Can.Pattern -> Can.Expr -> Can.Expr -> Maybe Rewrite
rewrite se pat@(A.At region _) rhs body
  | isFixedCall rhs || Set.null poly = Nothing
  | otherwise =
      do  whole <- typeOf pat
          let wholeKey = destructKey pat
              defs = [ (b, i) | (b, i) <- zip binders [1 ..], Set.member (_name b) poly, Set.member (_name b) used ]
              made = [ nameDef ctx region whole i b path | (b, i) <- defs, Just path <- [focus (_name b) pat] ]
              ctx1 =
                ctx { _typed = Typed
                        { _nodes = Map.union (Map.fromList (concatMap snd made ++ otherKinds pat)) nodes
                        , _defs = Map.union (Map.fromList ((wholeKey, whole) : [ (Recorder.defKey (_region b) (_name b), _type b) | (b, _) <- defs ])) (_defs (_typed ctx))
                        } }
              wholeId = defIdOf ctx wholeKey
              wholeIndex = Map.fromList (canonVars whole)
              copied marks =
                [ ((defIdOf ctx (Recorder.defKey (_region b) (_name b)), i), ms)
                | (b, _) <- defs, (v, i) <- canonVars (_type b)
                , Just w <- [Map.lookup v wholeIndex], Just ms <- [Map.lookup (wholeId, w) marks] ]
          return Rewrite
            { _ctx = ctx1
            , _whole = Can.Def (A.At region destructName) [] rhs
            , _names = map fst made
            , _own = Map.fromList [ (_name b, filter dead (map fst (canonVars (_type b)))) | (b, _) <- defs ]
            , _poly = poly
            , _mono = Set.fromList [ _name b | b <- binders, Set.notMember (_name b) poly ]
            , _marks = \marks -> Map.union (Map.fromList (copied marks)) marks
            }
  where
    ctx = seCtx se
    nodes = _nodes (_typed ctx)
    typeOf (A.At r p) = Map.lookup (Recorder.patKey r p) nodes
    binders = patBinders nodes pat
    poly = Set.fromList [ _name b | b <- binders, any dead (typeVarNames (_type b)) ]
    dead n = not (Map.member n (seEnv se))
    used = Set.fromList [ n | A.At _ (Can.VarLocal n) <- subExprs body ]

    -- the parts of a pattern as `_` and as a variable, for `focus` and `without` (a node is known by its region and its kind)
    otherKinds p@(A.At r _) =
      [ (Recorder.patKey r q, t) | Just t <- [typeOf p], q <- [Can.PAnything, Can.PVar partName] ] ++ concatMap otherKinds (parts p)


-- THE INSTANCES OF THE NAMES


-- a use's instance: the name, the number of its clone (the variable `_pvK`), and the key of the clone
data Instance = Instance N.Name Int [KeyPart]


-- instances that one evaluation of the right hand side can serve
data Group =
  Group
    { _entries :: Env                    -- the variables of the names at these instances
    , _bound :: [(N.Name, Int)]          -- the names that the group binds
    , _absent :: Set.Set N.Name          -- the names that it does not
    }


-- First fit, in the order of the requests. Two instances of one name never share a group: their keys differ, and so a variable does.
-- Without instances there is one group (the right hand side is evaluated, at the default types). The first group binds the names of one
-- type too.
groups :: Rewrite -> [Instance] -> [Group]
groups rw instances =
  case List.foldl' place [] (List.sortOn (\(Instance _ k _) -> k) instances) of
    [] -> [ finish True (Map.empty, []) ]
    gs -> zipWith finish (True : repeat False) gs
  where
    place gs (Instance name k key) =
      let mine = Map.fromList (zip (Map.findWithDefault [] name (_own rw)) key)
          fits (env, _) = and (Map.elems (Map.intersectionWith (==) env mine))
      in case break fits gs of
           (before, (env, names) : after) -> before ++ (Map.union env mine, names ++ [(name, k)]) : after
           (_, []) -> gs ++ [ (mine, [(name, k)]) ]
    finish isFirst (env, names) =
      Group env names (Set.union (if isFirst then Set.empty else _mono rw) (Set.difference (_poly rw) (Set.fromList (map fst names))))


-- The instances `_pvK` of a group's pattern at the class of their uses (S.sPvClass), as `specLet` binds them. A name whose whole type
-- is a variable is a reference in the pattern, and its use at a record or tuple reads the struct: the pattern unboxes it (Spec.Expr
-- fitPat). Only a right hand side without a value has such a type: `( model, k ) = Debug.todo ".."`.
atUses :: Map.Map String Class -> MPat -> MPat
atUses classes = go
  where
    use c v =
      case (c, Map.lookup v classes) of
        (CRef, Just struct@(CStruct _)) -> struct
        _ -> c
    go (MPat c n) =
      case n of
        PVar v -> MPat (use c v) n
        PAlias q v -> MPat (use c v) (PAlias (go q) v)
        PRecord fs -> MPat c (PRecord [ (i, v, use fc v) | (i, v, fc) <- fs ])
        PTuple ps -> MPat c (PTuple (map go ps))
        PCons h t -> MPat c (PCons (go h) (go t))
        PCtor name tag ps -> MPat c (PCtor name tag (map go ps))
        _ -> MPat c n


-- `name = case _d of focused -> _x` (or `_x.name` for a field of a record pattern) with the types of its nodes. The nodes of
-- one definition have regions of their own: from the start of the pattern, where no expression starts, to a made up end.
nameDef :: Ctx -> A.Region -> TType -> Int -> Binder -> (Can.Pattern, Maybe TPart) -> (Can.Def, [(Key, TType)])
nameDef ctx (A.Region start _) whole i b (focused, part) =
  ( Can.Def (A.At (_region b) (_name b)) [] (at 0 caseOf)
  , [ key 0 caseOf (_type b), key 1 wholeVar whole ]
      ++ case partType of
           Just t -> [ key 2 access (_type b), key 3 partVar t ]
           Nothing -> [ key 2 partVar (_type b) ]
  )
  where
    region k = A.Region start (P.fromWord64 (fromIntegral (4 * i + k)))
    at k e = A.At (region k) e
    key k e t = (Recorder.exprKey (region k) e, t)
    wholeVar = Can.VarLocal destructName
    partVar = Can.VarLocal partName
    access = Can.Access (at 3 partVar) (A.At (region 3) (_name b))
    caseOf = Can.Case (at 1 wholeVar) [ Can.CaseBranch focused (at 2 (maybe partVar (const access) partType)) ]
    partType = part >>= \(TPart r p) -> Map.lookup (Recorder.patKey r p) (_nodes (_typed ctx))



-- THE NAMES OF A PATTERN


data Binder =
  Binder
    { _name :: N.Name
    , _region :: A.Region
    , _type :: TType
    }


-- the names a pattern binds with the type that the recorder has for them (the node of a variable, of an `as` name; the field of a record pattern)
patBinders :: Map.Map Key TType -> Can.Pattern -> [Binder]
patBinders nodes pat@(A.At region p) =
  ( case p of
      Can.PVar n -> [ Binder n region t | Just t <- [here] ]
      Can.PAlias _ n -> [ Binder n region t | Just t <- [here] ]
      Can.PRecord names | Just fields <- here >>= fieldsOf -> [ Binder n region t | n <- names, Just t <- [Map.lookup n fields] ]
      _ -> []
  ) ++ concatMap (patBinders nodes) (parts pat)
  where
    here = Map.lookup (Recorder.patKey region p) nodes
    fieldsOf t = case strip t of { TRecord fields _ -> Just fields; _ -> Nothing }


parts :: Can.Pattern -> [Can.Pattern]
parts (A.At _ p) =
  case p of
    Can.PAlias inner _ -> [inner]
    Can.PPair a b -> [a, b]
    Can.PTriple a b c -> [a, b, c]
    Can.PList ps -> ps
    Can.PCons h t -> [h, t]
    Can.PCtor {} -> map Can._arg (Can._p_args p)
    _ -> []


-- a pattern with other parts (as many as `parts` gives)
withParts :: Can.Pattern -> [Can.Pattern] -> Can.Pattern
withParts pat@(A.At r p) new =
  case (p, new) of
    (Can.PAlias _ n, [inner]) -> A.At r (Can.PAlias inner n)
    (Can.PPair _ _, [a, b]) -> A.At r (Can.PPair a b)
    (Can.PTriple _ _ _, [a, b, c]) -> A.At r (Can.PTriple a b c)
    (Can.PList _, ps) -> A.At r (Can.PList ps)
    (Can.PCons _ _, [h, t]) -> A.At r (Can.PCons h t)
    -- by position: t5 has no update of a record with several constructors
    (Can.PCtor home tipe union name index args, _) ->
      A.At r (Can.PCtor home tipe union name index (zipWith (\arg q -> arg { Can._arg = q }) args new))
    _ -> pat


-- `_` at the place of a pattern (a let pattern always matches, so a part that binds nothing can go)
blank :: Can.Pattern -> Can.Pattern
blank (A.At r _) =
  A.At r Can.PAnything


partName :: N.Name
partName =
  N.fromString (String.fromChars "_x")


-- the pattern that binds only the part `name` comes from, as `_x`: the part itself, or the record whose field `name` is
focus :: N.Name -> Can.Pattern -> Maybe (Can.Pattern, Maybe TPart)
focus name pat@(A.At r p) =
  case p of
    Can.PVar n | n == name -> Just (here, Nothing)
    Can.PAlias _ n | n == name -> Just (here, Nothing)
    Can.PAlias inner _ -> focus name inner
    Can.PRecord names | name `elem` names -> Just (here, Just (TPart r p))
    _ ->
      case [ (i, found) | (i, Just found) <- zip [0 :: Int ..] (map (focus name) (parts pat)) ] of
        (i, (inside, field)) : _ -> Just (withParts pat [ if i == j then inside else blank q | (j, q) <- zip [0 ..] (parts pat) ], field)
        [] -> Nothing
  where
    here = A.At r (Can.PVar partName)


-- a record pattern
data TPart = TPart A.Region Can.Pattern_


-- the pattern without some of its names
without :: Set.Set N.Name -> Can.Pattern -> Can.Pattern
without gone pat@(A.At r p) =
  case p of
    Can.PVar n | Set.member n gone -> blank pat
    Can.PRecord names ->
      case filter (`Set.notMember` gone) names of
        [] -> blank pat
        left -> A.At r (Can.PRecord left)
    Can.PAlias inner n | Set.member n gone -> without gone inner
    _ -> withParts pat (map (without gone) (parts pat))
