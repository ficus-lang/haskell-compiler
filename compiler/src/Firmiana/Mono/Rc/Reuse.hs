{-# OPTIONS_GHC -Wall #-}
{-# LANGUAGE PatternGuards #-}
module Firmiana.Mono.Rc.Reuse
  ( lateOk
  , renameLocal
  , takeCall
  )
  where


-- Firmiana.Mono.Rc: late reuse and take calls.


import qualified Data.Map.Strict as Map
import qualified Data.Set as Set
import Firmiana.Mono.Borrow
import Firmiana.Mono.Class
import Firmiana.Mono.Ir
import Firmiana.Mono.Kernel (unsafeGetKernel, takeFor, vectorKernelId)
import Firmiana.Mono.Layout (leavesOf)

import Firmiana.Mono.Rc.Base (Env, Live, Ctx(..), fvOf, takeOn)
import Firmiana.Mono.Rc.TakeSet (inRange, takenIntoChange)



-- | can the drop of the owned scrutinee `r` be specialized where it dies (`lateSpec`)? `bset` are the reference variables its pattern
-- binds. The body is followed along its tail positions: an expression that does not name `r` is where `r` dies (anything may happen to
-- the pattern variables there); before that (a condition, the value of a `let`) `r` is not named and the pattern variables are only
-- looked at; an expression that uses `r` in another way names no pattern variable.
lateOk :: Ctx -> String -> Set.Set String -> MExpr -> Bool
lateOk ctx r bset = go
  where
    uses e = Map.member r (fvOf ctx e)
    usesB e = any (\v -> Set.member v bset) (Map.keys (fvOf ctx e))
    quiet e = not (uses e) && Set.null (Set.intersection bset (ownedVars (cOwn ctx) e))
    go e
      | not (uses e) = True
      | otherwise =
          case mNode e of
            MIf ((c, b) : rest) f -> quiet c && go b && go (if null rest then f else e { mNode = MIf rest f })     -- the rest of the chain is the else arm
            MLetVal _ v b -> quiet v && go b
            MSeq a b -> quiet a && go b
            MCase sc bs
              | MLocal n <- mNode sc -> if n == r then not (usesB e) else all (go . snd) bs
              | otherwise -> quiet sc && all (go . snd) bs
            _ -> not (usesB e)


-- | the expression (as the specializer makes it: no nodes of the Rc pass) with the local variable `a` renamed to `n`
renameLocal :: String -> String -> MExpr -> MExpr
renameLocal a n = go
  where
    go e = e { mNode = node (mNode e) }
    node x =
      case x of
        MLocal v | v == a -> MLocal n
        MCall f as -> MCall (go f) (map go as)
        MLam ps b -> MLam ps (go b)
        MIf bs f -> MIf [ (go c, go b) | (c, b) <- bs ] (go f)
        MLetVal v y b -> MLetVal v (go y) (go b)
        MSeq y z -> MSeq (go y) (go z)
        MCase sc bs -> MCase (go sc) [ (q, go b) | (q, b) <- bs ]
        MAccess y f i -> MAccess (go y) f i
        MUpdate y fs -> MUpdate (go y) [ (f, go v) | (f, v) <- fs ]
        MRecord fs -> MRecord [ (f, go v) | (f, v) <- fs ]
        MTuple xs -> MTuple (map go xs)
        MList xs -> MList (map go xs)
        MReuse t kept b -> MReuse t kept (go b)
        MFreeTok t b -> MFreeTok t (go b)
        other -> other


-- S6, TAKE (docs/STAGE4-S6.md). `unsafeGet i a` gives a counted copy of the element, so while the array holds its reference the element
-- is shared and an update of it copies (`Array.setHelp`: the subtree is read, updated, and stored back at the same index). When
--   * `a` is an owned variable and the element is a plain reference,
--   * `i` is a variable or a literal,
--   * in `rest` (what is evaluated after the read) every use of `a` is the array of `unsafeSet i _ a` with the same `i`, whose stored
--     value does not use `a`, with at most one such update on a path and at least one in all,
-- the read becomes `unsafeTake i a`: the element is moved out of a unique array, which then holds a placeholder at `i` that nothing can
-- see (the update overwrites it, a path without the update only drops the array). `a` is only borrowed by the take.
-- VEC-REC: of a Vector the update may also be `set i _ a`, where the index is known to be in range and the take pays
-- (Firmiana.Mono.Rc.TakeSet). `taken`: the variables that the read binds
takeCall :: Ctx -> Env -> Live -> MExpr -> [String] -> [MExpr] -> Maybe MExpr
takeCall ctx env live v taken rest =
  case mNode v of
    MCall h [i, a]
      | takeOn, MKernel name key <- mNode h, Just (takeName, setName) <- takeFor name, elemOk name key
      -- the array must die at its update: when it is used after the whole expression (an inlined `Vector.update` of a vector that the
      -- caller still holds) the update gets a count first, and the take would empty a vector that is shared afterwards
      , MLocal t <- mNode a, Map.member t env, not (Set.member t live), indexAtom i
      , once [setName] t i || (name == vectorKernelId "unsafeGet" && once [setName, vectorKernelId "set"] t i && inRange ctx i t && takenIntoChange ctx t taken rest) ->
          Just v { mNode = MCall h { mNode = MKernel takeName key } [i, a] }
    _ -> Nothing
  where
    -- a JsArray holds words: only a plain reference is taken. A Vector (V1) holds its elements flat: a reference, or a struct with
    -- reference components (a struct of scalars is copied by the read, there is nothing to take)
    elemOk name key
      | name == unsafeGetKernel = key == Key [ByClass CRef] && mRep v == CRef
      | otherwise = CRef `elem` leavesOf (mRep v)
    indexAtom i = case mNode i of { MLocal _ -> True; MLit _ -> True; _ -> False }
    sameAtom i j = case (mNode i, mNode j) of { (MLocal x, MLocal y) -> x == y; (MLit x, MLit y) -> x == y; _ -> False }
    uses t e = Map.member t (fvOf ctx e)
    once setNames t i = case mapM (updatesOf setNames t i) rest of { Just counts -> maximum (0 : counts) == 1; Nothing -> False }
    -- the largest number of updates of `t` at `i` on a path through `e`; Nothing when `t` is used in another way
    updatesOf :: [String] -> String -> MExpr -> MExpr -> Maybe Int
    updatesOf setNames t i e
      | not (uses t e) = Just 0
      | MCall h [j, x, a] <- mNode e, MKernel name _ <- mNode h, name `elem` setNames, MLocal t' <- mNode a, t' == t =
          if sameAtom i j && not (uses t x) then Just 1 else Nothing
      | otherwise =
          let one = updatesOf setNames t i
              atMostOne r = case r of { Just k | k <= 1 -> r; _ -> Nothing }
          in atMostOne $
             case mNode e of
               MIf bs f -> do { cs <- mapM (one . fst) bs; xs <- mapM (one . snd) bs; y <- one f; return (sum cs + maximum (y : xs)) }
               MCase sc bs -> do { c <- one sc; xs <- mapM (one . snd) bs; return (c + maximum (0 : xs)) }
               _ | null (children e) -> Nothing
                 | otherwise -> fmap sum (mapM one (children e))
