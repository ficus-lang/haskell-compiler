{-# OPTIONS_GHC -Wall #-}
{-# LANGUAGE PatternGuards #-}
module Firmiana.Mono.Rc.TakeSet
  ( inRange
  , takenIntoChange
  )
  where


-- VEC-REC slice 3 (docs/notes/VEC-REC.md): when `Vector.set i x v` may end a take (Firmiana.Mono.Rc.Reuse.takeCall) of `Vector.get i v`.
--
-- `set` returns its vector as it is when the index is out of range, so a placeholder at `i` could be seen then: the read must stand in a
-- branch where `0 <= i && i < length v` is true (`inRange`; `Vector.get` makes that test). Firmiana.Mono.TakeCheck proves the same again.
--
-- The take pays only where a reference of the old element is consumed by the new value of a field (`push x u.items`): then the object is
-- unique and is updated in place, where it was copied each time. A reference that is only put back would cost more (`takenIntoChange`).


import qualified Data.Map.Strict as Map
import qualified Data.Set as Set
import Firmiana.Mono.Class
import Firmiana.Mono.Free (patBinders, refClass)
import Firmiana.Mono.Ir
import Firmiana.Mono.Kernel (kernelSig, vectorKernelId)

import Firmiana.Mono.Rc.Base (Ctx(..))



-- THE TEST


-- | is `0 <= i && i < length t` true here? `cConds` are the conditions of the branches around, each with its branch, in which neither
-- name may be bound again
inRange :: Ctx -> MExpr -> String -> Bool
inRange ctx i t =
  notNegative && any (holds below) (cConds ctx)
  where
    notNegative = case mNode i of { MLit (LInt n) -> n >= 0; _ -> any (holds atLeast0) (cConds ctx) }
    holds test (c, b) = any test (conjuncts c) && not (binds names b)
    names = case mNode i of { MLocal n -> [t, n]; _ -> [t] }
    atLeast0 e = case ordering "le" e of { Just (zero, j) | MLit (LInt 0) <- mNode zero -> same j; _ -> False }
    below e = case ordering "lt" e of { Just (j, len) -> same j && lengthOf len; _ -> False }
    lengthOf e =
      case mNode e of
        MCall h [v] | MKernel name _ <- mNode h, name == vectorKernelId "length", MLocal n <- mNode v -> n == t
        _ -> False
    same j =
      case (mNode i, mNode j) of
        (MLocal a, MLocal b) -> a == b
        (MLit (LInt a), MLit (LInt b)) -> a == b
        _ -> False


conjuncts :: MExpr -> [MExpr]
conjuncts e =
  case mNode e of
    MCall h [a, b] | MKernel "elm/core:Basics.and" _ <- mNode h -> conjuncts a ++ conjuncts b
    _ -> [e]


ordering :: String -> MExpr -> Maybe (MExpr, MExpr)
ordering op e =
  case mNode e of
    MCall h [a, b] | MKernel name key <- mNode h, name == "elm/core:Basics." ++ op, key == Key [ByType (TyCon "elm/core:Basics.Int" [])] -> Just (a, b)
    _ -> Nothing


binds :: [String] -> MExpr -> Bool
binds names e =
  here || any (binds names) (children e)
  where
    here =
      case mNode e of
        MLetVal n _ _ -> n `elem` names
        MLam ps _ -> any ((`elem` names) . fst) ps
        MCase _ bs -> or [ v `elem` names | (p, _) <- bs, (v, _) <- patBinders p ]
        _ -> False



-- THE CHANGED FIELDS


-- | the variables that hold references of the old element as they are, and those whose value was made from them
data Old = Old (Set.Set String) (Set.Set String)


-- | `taken`: the variables that the read binds; `rest`: what follows it. Is there a `set _ x t` where the value of a changed field in `x`
-- consumes a reference of the old element?
takenIntoChange :: Ctx -> String -> [String] -> [MExpr] -> Bool
takenIntoChange ctx t taken =
  any (updates ctx t (Old (Set.fromList taken) Set.empty))


updates :: Ctx -> String -> Old -> MExpr -> Bool
updates ctx t = go
  where
    go old e =
      case mNode e of
        MCall h [_, x, v] | MKernel name _ <- mNode h, name == vectorKernelId "set", MLocal n <- mNode v, n == t -> changed ctx old x
        MLetVal n v b -> go old v || go (bound ctx old v [(n, mRep v)]) b
        MCase s bs -> go old s || or [ go (bound ctx old s (patBinders p)) b | (p, b) <- bs ]
        _ -> any (go old) (children e)


-- | the new element, or a field of it: a field that is a reference of the old element as it was is not changed
changed :: Ctx -> Old -> MExpr -> Bool
changed ctx old x =
  case mNode x of
    MSeq _ b -> changed ctx old b
    MLetVal n v b -> changed ctx (bound ctx old v [(n, mRep v)]) b
    MIf bs f -> any (changed ctx old) (f : map snd bs)
    MCase s bs -> or [ changed ctx (bound ctx old s (patBinders p)) b | (p, b) <- bs ]
    MRecord fs -> any (changed ctx old . snd) fs
    MUpdate _ fs -> any (changed ctx old . snd) fs
    MTuple xs -> any (changed ctx old) xs
    _ -> consumes ctx old x


-- | does the evaluation consume a reference of the old element?
consumes :: Ctx -> Old -> MExpr -> Bool
consumes ctx old@(Old _ made) e =
  case mNode e of
    MLocal n -> Set.member n made
    MLetVal n v b -> consumes ctx old v || consumes ctx (bound ctx old v [(n, mRep v)]) b
    MCase s bs -> consumes ctx old s || or [ consumes ctx (bound ctx old s (patBinders p)) b | (p, b) <- bs ]
    MCall h args ->
      case mNode h of
        MKernel name key | Just sg <- kernelSig name key -> or (zipWith (argument . (== 'o')) sg args)
                         | otherwise -> any (argument False) args
        MGlobal c | Just d <- Map.lookup c (cClones ctx), mdKind d == Function -> or (zipWith (argument . (== Owned)) (paramOwns d ++ repeat Owned) args)
        _ -> any (argument True) args
    MRecord fs -> any (argument True . snd) fs
    MTuple xs -> any (argument True) xs
    MList xs -> any (argument True) xs
    _ -> any (consumes ctx old) (children e)
  where
    argument owned a = (owned && refClass (mRep a) && isOld old a) || consumes ctx old a


isOld :: Old -> MExpr -> Bool
isOld old@(Old views _) e =
  case mNode e of
    MLocal n -> Set.member n views
    MAccess r _ _ -> isOld old r
    _ -> False


-- | what the variables that take `v` (or its parts) hold
bound :: Ctx -> Old -> MExpr -> [(String, Class)] -> Old
bound ctx old@(Old views made) v bs =
  let names = Set.fromList (map fst bs)
      refs = Set.fromList [ n | (n, c) <- bs, refClass c ]
      views' = Set.difference views names
      made' = Set.difference made names
  in if isOld old v then Old (Set.union refs views') made'
     else if consumes ctx old v then Old views' (Set.union refs made')
     else Old views' made'
