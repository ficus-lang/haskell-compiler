{-# OPTIONS_GHC -Wall #-}
module Ficus.Mono.Spec.DestructNumber
  ( destructCopies
  )
  where


-- Ficus.Mono.Spec (NUMLET): the `number` variables of a destructuring let.
--
--     ( r, _ ) = ( { p = 3, q = "x" }, n )
--
-- Elm generalizes the variables a let pattern binds, like a definition: `r : { p : number, q : String }`, and each use of `r`
-- is an instance (a Float at `( n, r ) : ( Int, { p : Float, q : String } )`).  The specializer binds the pattern once, in the
-- clone it is in, so a `number` variable of the pattern that this clone does not name is a dead one and is defaulted to Int:
-- the variable `r` had the class of an Int record where it is bound and the class of a Float record where it is used (in a
-- lifted lambda the capture and the call then disagreed, and gcc refused the C).
--
-- Here the instance is read off the uses of the bound names in the body, for every variable of the pattern's names that is
-- dead here (`number`, `comparable`, `appendable`, a plain variable, a row), and keyed as a clone's key part (Spec.Keys).
-- When every use agrees, the pattern and the expression are specialized once with those entries, as a clone is. When the
-- uses disagree (COMPAT-fix1: `{ h } = { h = \x -> x - 3 }`, then `h 5` and `h 2.5`), each group of agreeing uses has a copy
-- of its own (Spec.Expr specDestructCopies). A variable that one use leaves unknown (a use inside a polymorphic local function)
-- stays at its default. Entries equal to the default (Int, a reference) are left out, so a let that needs no change is not touched.
--
-- COMPAT-fix1 also added the plain variables and rows: `( getter, _ ) = ( .a, .. )` has `getter : { r | a : t } -> t` with
-- `t` and `r` dead; the accessor took a record of references, and the use passed a record of Ints (a segfault).


import qualified Data.List as List
import qualified Data.Map.Strict as Map
import qualified Data.Set as Set
import qualified AST.Canonical as Can
import qualified AST.Prim.Name as N
import qualified Reporting.Annotation as A
import Ficus.Mono.Class
import Ficus.Mono.Determined (subExprs, substitute)
import Ficus.Mono.Spec.Base (Env, SEnv(..))
import Ficus.Mono.Spec.DestructShared (sharedTypes)
import Ficus.Mono.Erase (Reps)
import Ficus.Mono.Spec.Types (mtypeOf, rowFieldsT, boxed, classOfT, appClassOf)
import Type.Dump (Ctx(..))
import Type.Readout
import qualified Type.Recorder as Recorder


-- | the copies of the pattern: per copy the entries to add to the environment of the pattern and its expression, and the uses
-- (name, region) that read the names of this copy. One copy (or none) is the NUMLET case: the uses agree, the pattern is
-- specialized once. More than one (COMPAT-fix1): a `number` variable is used at two types (`{ h } = { h = \x -> x - 3 }`, then
-- `h 5` and `h 2.5`), as Elm allows for a generalized name; each copy binds the pattern again with its own instance.
destructCopies :: Reps -> SEnv -> Can.Pattern -> Can.Expr -> [(Env, [(N.Name, A.Region)])]
destructCopies enums se pat body =
  [ (Map.filterWithKey (\n part -> not (isDefault n part)) a, us) | (a, us) <- copies ]
  where
    env = seEnv se
    nodes = _nodes (_typed (seCtx se))
    dead n = not (Map.member n env)
    -- the default of a dead variable (Int for a `number`, a reference for a plain variable) needs no entry: a let that needs no
    -- change is not touched (a `comparable` at Int does: its default is a reference)
    kinds = Map.fromList [ (n, k) | (_, _, vs) <- binders, (n, k) <- vs ]
    isDefault n part =
      case Map.lookup n kinds of
        Just (Just KNumber) -> part == ByType (TyCon "elm/core:Basics.Int" [])
        Just (Just KAny) -> part == ByClass CRef
        _ -> False

    -- the names the pattern binds and their generalized types, only those with a variable that is dead here
    binders = [ (name, t, vs) | (name, t) <- patBinders nodes pat, let vs = deadVars dead t, not (null vs) ]

    uses name =
      [ A.At region e | A.At region e@(Can.VarLocal n) <- subExprs body, n == name ]

    -- per use: the instance of each variable (Nothing: not an exact type here)
    perUse :: [((N.Name, A.Region), Map.Map String (Maybe KeyPart))]
    perUse =
      [ ((name, region), one t vs (A.At region e)) | (name, t, vs) <- binders, A.At region e <- uses name ]

    -- a variable that one use leaves unknown stays at its default everywhere (as before COMPAT-fix1)
    -- INTEG-13: a variable of a use that a destructuring let inside the body decides, read off the uses of its names (Spec.DestructShared)
    shared = sharedTypes (patBinders nodes) (\region e -> Map.lookup (Recorder.exprKey region e) nodes) body
    unknown = Set.fromList [ n | (_, m) <- perUse, (n, Nothing) <- Map.toList m ]
    assigns = [ (u, Map.fromList [ (n, p) | (n, Just p) <- Map.toList m, Set.notMember n unknown ]) | (u, m) <- perUse ]

    -- uses that agree on their common variables share a copy (the first that fits, in the order of the uses)
    copies = foldl add [] assigns
    add cs (u, a) =
      case break (fits a . fst) cs of
        (before, (a', us) : after) -> before ++ (Map.union a' a, us ++ [u]) : after
        _ -> cs ++ [(a, [u])]
    fits a a' = and (Map.elems (Map.intersectionWith (==) a a'))

    one scheme vs (A.At region e) =
      case Map.lookup (Recorder.exprKey region e) nodes of
        Nothing -> Map.fromList [ (n, Nothing) | (n, _) <- vs ]
        Just useType ->
          case matchT scheme useType of
            Left _ -> Map.fromList [ (n, Nothing) | (n, _) <- vs ]
            Right sub -> Map.fromList [ (n, exact kind (fmap (substitute shared) (Map.lookup n sub))) | (n, kind) <- vs ]

    -- the part of a clone's key (Spec.Keys.keyFor) for the instance; a dead variable of the use is the default (as `nodeType`
    -- does), a variable of the clone is its key
    exact kind (Just u0) =
      let u = applyDefault dead u0
          byType = case mtypeOf env u of { Right m -> Just (ByType m); Left _ -> Nothing }
      in case kind of
           Nothing -> ByLayout <$> rowFieldsT enums env u
           Just KAny -> Just (ByClass (boxed (classOfT enums env u)))
           Just KAppendable -> Just (ByApp (appClassOf enums env u))
           Just _ -> byType
    exact _ Nothing = Nothing


-- the variables of a type that `dead` holds for, with their kind (Nothing: a row, the `r` of `{ r | m : number }`)
deadVars :: (String -> Bool) -> TType -> [(String, Maybe Kind)]
deadVars dead t =
  List.nub $
    case t of
      TCon _ _ args -> concatMap go args
      TFun a b -> go a ++ go b
      TRecord fields ext -> concatMap go (Map.elems fields) ++ maybe [] ext' ext
      TPair a b -> go a ++ go b
      TTriple a b c -> go a ++ go b ++ go c
      TVar n k _ | dead n -> [(n, Just k)]
      TAlias _ _ args real -> concatMap (go . snd) args ++ go real
      _ -> []
  where
    go = deadVars dead
    ext' e = case e of { TVar n _ _ | dead n -> [(n, Nothing)]; _ -> go e }


-- the names a pattern binds with the type that the recorder has for them (the node of a variable, `as` name; the field of a record pattern)
patBinders :: Map.Map Recorder.Key TType -> Can.Pattern -> [(N.Name, TType)]
patBinders nodes (A.At region p) =
  case p of
    Can.PVar n -> [ (n, t) | Just t <- [here] ]
    Can.PAlias inner n -> [ (n, t) | Just t <- [here] ] ++ patBinders nodes inner
    Can.PRecord names ->
      case fmap strip here of
        Just (TRecord fields _) -> [ (n, t) | n <- names, Just t <- [Map.lookup n fields] ]
        _ -> []
    Can.PPair a b -> patBinders nodes a ++ patBinders nodes b
    Can.PTriple a b c -> patBinders nodes a ++ patBinders nodes b ++ patBinders nodes c
    Can.PList ps -> concatMap (patBinders nodes) ps
    Can.PCons h t -> patBinders nodes h ++ patBinders nodes t
    Can.PCtor {} -> concatMap (\(Can.PatternCtorArg _ _ a) -> patBinders nodes a) (Can._p_args p)
    _ -> []
  where
    here = Map.lookup (Recorder.patKey region p) nodes
