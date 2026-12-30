{-# OPTIONS_GHC -Wall #-}
-- | COMPAT-FIX2, case 3: an argument in the place of a parameter that is held as a reference.
--
-- `main = game view update { x = 0, y = 0 }`: `game` is polymorphic in its memory, so its parameter is a reference and a record comes to
-- it in a box. Where the specializer puts `main`'s arguments into the functions made inside `game` (Firmiana.Mono.CliProgram,
-- BrowserProgram, WrapperMain), the record stands where the reference was. As an argument, or as a part of a constructor, record, tuple or
-- list the generator boxes it. Anywhere else (the value of a `let`, a branch, a result) nothing does, and what follows takes it for a
-- reference (Firmiana.Mono.ReprCheck refuses the program). There it is given to `identity` at a reference, a call as any other: its
-- argument is boxed and its result is the reference.
module Firmiana.Mono.BoxArg
  ( boxAt
  , withIdentity
  , mapChildren
  )
  where


import qualified Data.Map.Strict as Map

import Firmiana.Mono.Class
import Firmiana.Mono.Ir


-- | stands for the clone of `identity` until `withIdentity` makes it
identityId :: CloneId
identityId = CloneId (-1)


-- | the expression where a value of the class is wanted and nothing converts it
boxAt :: Class -> MExpr -> MExpr
boxAt want e =
  case (want, mRep e) of
    (CRef, CStruct _) -> MExpr CRef (MCall (MExpr CRef (MGlobal identityId)) [e])
    _ -> e


-- | the clones with the clone of `identity` under the given number, if one of them needs it
withIdentity :: CloneId -> Map.Map CloneId MDef -> Maybe (Map.Map CloneId MDef)
withIdentity new done
  | any (maybe False (elem identityId . exprRefs) . mdBody) (Map.elems done) =
      Just (Map.insert new identityDef (Map.map (\d -> d { mdBody = fmap named (mdBody d) }) done))
  | otherwise = Nothing
  where
    named = renamed (\c -> if c == identityId then new else c)
    identityDef =
      MDef { mdClone = new, mdName = "elm/core:Basics.identity", mdKey = Key [ByClass CRef], mdKind = Function, mdParams = [("x", CRef)]
           , mdResult = CRef, mdBody = Just (MExpr CRef (MLocal "x")), mdInit = Nothing, mdNeeds = [], mdLifted = Nothing
           , mdVars = [0], mdOwn = [], mdTwin = Nothing, mdCapsOwned = False, mdToken = Nothing, mdResType = Nothing }


renamed :: (CloneId -> CloneId) -> MExpr -> MExpr
renamed f e =
  case mNode e of
    MGlobal c -> e { mNode = MGlobal (f c) }
    _ -> mapChildren (renamed f) e


-- the node with `f` applied to its direct sub-expressions (the specializer's nodes only)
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
