{-# OPTIONS_GHC -Wall #-}
{-# LANGUAGE PatternGuards #-}
module Firmiana.Mono.CliProgram
  ( unfoldMain
  , substLocals
  , freeLocals
  , mapChildren
  )
  where


-- Firmiana IO-a (docs/IO-DESIGN.md IO-D1 and its amendment): `main = Cli.program f t` on the C path.
--
-- `Cli.program` (overlay/Cli.fmn) is a function whose body is a literal `Platform.worker { init = \_ -> ..., ... }`; the specializer
-- clones it like any function (its worker call becomes `Platform.worker init'` with init' a clone of its own, whose body refers to the
-- parameters `f` and `t` as locals), and records its update and subscriptions (which refer to no parameter). The C generator and the
-- manager table read the worker call from `main`'s body only. So, right after the specializer has drained the program and before its
-- worker and manager phases append to `main`'s worker call, `main`'s body `program' a b` is replaced by the worker call of `program'`,
-- and the locals of the parameters in init' are replaced by the arguments `a` and `b`. The arguments are `main`'s own expressions:
-- they must be closed (no local of `main`), so moving them into init' keeps their meaning (they are pure; init' runs once). The clone
-- `program'` is then unreferenced and drops out of the program. Any other shape of `main` is left alone (the generator reports it).


import qualified Data.Map.Strict as Map
import qualified Data.Set as Set

import Firmiana.Mono.Free (patVars)
import Firmiana.Mono.Ir


-- | `main`'s clone (the root) and the clones of the program; Left: a message for a `main` that calls a worker function in a way this
-- cannot unfold
unfoldMain :: CloneId -> Map.Map CloneId MDef -> Either String (Map.Map CloneId MDef)
unfoldMain root done =
  case Map.lookup root done >>= mdBody of
    Just (MExpr cls (MCall (MExpr _ (MGlobal p)) args))
      | Just pd <- Map.lookup p done
      , Just (MExpr _ (MCall wk@(MExpr _ (MKernel "elm/core:Platform.worker" _)) [MExpr ic (MGlobal i)])) <- mdBody pd
      , Just idef <- Map.lookup i done ->
          if length args /= length (mdParams pd) then
            Left ("main applies " ++ mdName pd ++ " (a function whose body is a Platform.worker) to " ++ show (length args)
                  ++ " arguments; it takes " ++ show (length (mdParams pd)))
          else if not (all closed args) then
            Left ("main = " ++ mdName pd ++ " ...: an argument uses a local of main; write it as a top level definition")
          else if any (capturesParam pd) [ d | d <- Map.elems done, mdLifted d `elem` [Just p, Just i], mdClone d /= i ] then
            Left ("internal: a function inside " ++ mdName pd ++ " captures one of its parameters")
          else
            let sub = Map.fromList (zip (map fst (mdParams pd)) args)
                idef' = idef { mdBody = fmap (substLocals sub) (mdBody idef), mdLifted = Just root }
                rootDef = (done Map.! root) { mdBody = Just (MExpr cls (MCall wk [MExpr ic (MGlobal i)])) }
            in Right (Map.insert i idef' (Map.insert root rootDef done))
    _ -> Right done
  where
    closed e = Set.null (freeLocals e)
    capturesParam pd d = any (\(n, _) -> maybe False (Set.member n . freeLocals) (mdBody d) && n `notElem` map fst (mdParams d)) (mdParams pd)


-- the locals an expression uses that it does not bind
freeLocals :: MExpr -> Set.Set String
freeLocals e =
  case mNode e of
    MLocal n -> Set.singleton n
    MLetVal n v b -> Set.union (freeLocals v) (Set.delete n (freeLocals b))
    MCase s bs -> Set.unions (freeLocals s : [ foldr Set.delete (freeLocals b) (patVars p) | (p, b) <- bs ])
    MLam ps b -> foldr (Set.delete . fst) (freeLocals b) ps
    _ -> Set.unions (map freeLocals (children e))


-- replace the free occurrences of the given locals (binders shadow)
substLocals :: Map.Map String MExpr -> MExpr -> MExpr
substLocals sub e
  | Map.null sub = e
  | otherwise =
      case mNode e of
        MLocal n | Just a <- Map.lookup n sub -> a
        MLetVal n v b -> e { mNode = MLetVal n (substLocals sub v) (substLocals (Map.delete n sub) b) }
        MCase s bs -> e { mNode = MCase (substLocals sub s) [ (p, substLocals (foldr Map.delete sub (patVars p)) b) | (p, b) <- bs ] }
        MLam ps b -> e { mNode = MLam ps (substLocals (foldr (Map.delete . fst) sub ps) b) }
        _ -> mapChildren (substLocals sub) e


-- the node with `f` applied to its direct sub-expressions (the specializer's nodes only: this runs before every later pass)
mapChildren :: (MExpr -> MExpr) -> MExpr -> MExpr
mapChildren f x@(MExpr c node) =
  case node of
    MCall h args -> MExpr c (MCall (f h) (map f args))
    MLam ps b -> MExpr c (MLam ps (f b))
    MIf bs e -> MExpr c (MIf [ (f a, f b) | (a, b) <- bs ] (f e))
    MLetVal n v b -> MExpr c (MLetVal n (f v) (f b))
    MSeq a b -> MExpr c (MSeq (f a) (f b))
    MCase s bs -> MExpr c (MCase (f s) [ (p, f b) | (p, b) <- bs ])
    MAccess r n i -> MExpr c (MAccess (f r) n i)
    MUpdate r fs -> MExpr c (MUpdate (f r) [ (n, f v) | (n, v) <- fs ])
    MRecord fs -> MExpr c (MRecord [ (n, f v) | (n, v) <- fs ])
    MTuple xs -> MExpr c (MTuple (map f xs))
    MList xs -> MExpr c (MList (map f xs))
    _ -> x
