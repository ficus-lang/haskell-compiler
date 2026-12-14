{-# OPTIONS_GHC -Wall #-}
module Ficus.Mono.Spec.DestructNumber
  ( destructNumbers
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
-- Here the instance is read off the uses of the bound names in the body: when every use of a `number` variable (of all the
-- names the pattern binds) has the same exact type, the pattern and the expression are specialized with that type for the
-- variable, as a clone is.  When the uses differ, or one of them is not an exact type here (a use inside a polymorphic local
-- function), nothing changes: the variable stays at its default.  The result is a part of the environment of the clone for
-- the pattern and its expression only; it holds no variable that is Int, so a let that needs no change is not touched.


import qualified Data.List as List
import qualified Data.Map.Strict as Map
import qualified AST.Canonical as Can
import qualified AST.Prim.Name as N
import qualified Reporting.Annotation as A
import Ficus.Mono.Class
import Ficus.Mono.Determined (subExprs)
import Ficus.Mono.Spec.Base (Env, SEnv(..))
import Ficus.Mono.Spec.Types (mtypeOf)
import Type.Dump (Ctx(..))
import Type.Readout
import qualified Type.Recorder as Recorder


-- | the entries (`number` variable -> exact type) to add to the environment of the pattern and its expression
destructNumbers :: SEnv -> Can.Pattern -> Can.Expr -> Env
destructNumbers se pat body =
  Map.fromList [ (n, ByType m) | (n, Just [m]) <- Map.toList verdicts, m /= intType ]
  where
    env = seEnv se
    nodes = _nodes (_typed (seCtx se))
    dead n = not (Map.member n env)
    intType = TyCon "elm/core:Basics.Int" []

    -- the names the pattern binds and their generalized types, only those with a `number` variable that is dead here
    binders = [ (name, t) | (name, t) <- patBinders nodes pat, not (null (numberVars dead t)) ]

    uses name =
      [ A.At region e | A.At region e@(Can.VarLocal n) <- subExprs body, n == name ]

    -- per variable: the exact types of its instances (Nothing: one is unknown), over every use of every name
    verdicts :: Map.Map String (Maybe [MType])
    verdicts = Map.map (fmap List.nub) (Map.unionsWith both [ instancesOf name t | (name, t) <- binders ])

    both (Just xs) (Just ys) = Just (xs ++ ys)
    both _ _ = Nothing

    instancesOf name scheme =
      Map.unionsWith both
        ( Map.fromList [ (n, Just []) | n <- numberVars dead scheme ]
        : [ one scheme (A.At region e) | A.At region e <- uses name ] )

    one scheme (A.At region e) =
      let vars = numberVars dead scheme
      in case Map.lookup (Recorder.exprKey region e) nodes of
           Nothing -> Map.fromList [ (n, Nothing) | n <- vars ]
           Just useType ->
             case matchT scheme useType of
               Left _ -> Map.fromList [ (n, Nothing) | n <- vars ]
               Right sub -> Map.fromList [ (n, exact (Map.lookup n sub)) | n <- vars ]

    -- a dead variable of the use is the default (as `nodeType` does), a variable of the clone is its key
    exact (Just u) = case mtypeOf env (applyDefault dead u) of { Right m -> Just [m]; Left _ -> Nothing }
    exact Nothing = Nothing


-- the `number` variables of a type that `dead` holds for
numberVars :: (String -> Bool) -> TType -> [String]
numberVars dead t =
  List.nub $
    case t of
      TCon _ _ args -> concatMap go args
      TFun a b -> go a ++ go b
      TRecord fields ext -> concatMap go (Map.elems fields) ++ maybe [] go ext
      TPair a b -> go a ++ go b
      TTriple a b c -> go a ++ go b ++ go c
      TVar n KNumber _ | dead n -> [n]
      TAlias _ _ args real -> concatMap (go . snd) args ++ go real
      _ -> []
  where
    go = numberVars dead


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
