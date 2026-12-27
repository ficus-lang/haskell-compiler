{-# OPTIONS_GHC -Wall #-}
{-# LANGUAGE PatternGuards #-}
module Firmiana.Mono.UnboxCapture
  ( Caps
  , usedIn
  , capturedRefFields
  , demoteFields
  )
  where

-- Firmiana ITER-fix: pattern variables of a worker site (Firmiana.Mono.Unbox, rule 2) that only a closure uses.
--
-- A lifted lambda or local function takes its captured values by name where its closure is built (`MGlobal` of the lifted clone; the
-- names are in Firmiana.Mono.Free.captures), so a pattern variable that the alternative uses only inside such a closure (`Yield a next ->
-- Cons a (makeLazy (\() -> help step next))`) has no `MLocal` in the alternative. Unbox's `occurs` missed it: the variable was not bound
-- from its slots, and the free name became an extra parameter of the enclosing functions (C that does not compile: `f1_init(0)` with
-- two parameters). Any case on a worker's call has this shape; Iter fusion (ITER-b) makes it common, because the step of a fused range
-- or `take` is a worker.
--
--   * `usedIn`: a variable is used by the alternative when it occurs or a clone that the alternative refers to captures it.
--   * `capturedRefFields` and `demoteFields`: a closure captures the variable at the pattern's class, a reference, but the layout of the
--     worker may hold the field as a struct (ITER-b: `next` once IterState has made the state a struct; Unbox's bindField then makes the
--     variable the struct, which is right only where every use is an argument). Such a field is held as a reference in the layout of the
--     worker's family instead: the constructor leaves box the struct (Unbox's fieldClasses), and the site binds the variable to the
--     reference slot, as for any other reference field.
-- Programs without such a site are unchanged.

import qualified Data.Map.Strict as Map
import qualified Data.Set as Set

import Firmiana.Mono.Class
import Firmiana.Mono.Ir
import Firmiana.Mono.UnboxBoxedField (boxedUsesOnly, matchSwitch)
import Firmiana.Mono.UnboxClosure (closureSlotsOn)


-- | the captured variables of each lifted clone (Firmiana.Mono.Free.captures)
type Caps = Map.Map CloneId [(String, Class)]


-- | the variable occurs in the expression, or a clone that the expression refers to captures it
usedIn :: Caps -> String -> MExpr -> Bool
usedIn caps x e = occursL e || capturedBy caps x e
  where
    occursL y = case mNode y of { MLocal n -> n == x; _ -> any occursL (children y) }


capturedBy :: Caps -> String -> MExpr -> Bool
capturedBy caps x e = any (\r -> any ((== x) . fst) (Map.findWithDefault [] r caps)) (exprRefs e)


-- | the fields (callee, tag, field index) that a site of the program binds to a reference pattern variable that a closure in the
-- alternative captures (or an alias of it), or (CLO-RET 4) that it uses where the variable cannot be a struct: a case on a saturated call of a clone, directly or through `let v = g args in case v of ..`
capturedRefFields :: Caps -> [MDef] -> Set.Set (CloneId, Int, Int)
capturedRefFields caps defs
  | Map.null caps = Set.empty
  | otherwise = Set.fromList (concat [ go b | d <- defs, Just b <- [mdBody d] ])
  where
    arity = Map.fromList [ (mdClone d, length (mdParams d)) | d <- defs ]
    go e = here e ++ concatMap go (children e)
    here e =
      case mNode e of
        MCase s alts | Just g <- calleeOf s -> fields g alts
        MLetVal v s body | Just g <- calleeOf s, MCase sc alts <- mNode body, MLocal v' <- mNode sc, v' == v -> fields g alts
        _ -> []
    calleeOf s =
      case mNode s of
        MCall h as | MGlobal g <- mNode h, Map.lookup g arity == Just (length as) -> Just g
        _ -> Nothing
    fields g alts =
      [ (g, t, i)
      | (MPat _ (PCtor _ t ps), b) <- alts
      , (i, MPat CRef (PVar x)) <- zip [0 ..] ps
      , any (\y -> capturedBy caps y b) (aliasesOf x b) || (matchSwitch || closureSlotsOn) && not (boxedUsesOnly x b) ]


-- | the variable and its aliases (`let y = x`, transitively: a lifted partial application `inside step next` binds its arguments so,
-- and its closure captures the alias; Unbox's dropAliasesOf would remove the let)
aliasesOf :: String -> MExpr -> [String]
aliasesOf x b = Set.toList (grow (Set.singleton x))
  where
    lets = collect b
    collect e = (case mNode e of { MLetVal y v _ | MLocal z <- mNode v -> [(y, z)]; _ -> [] }) ++ concatMap collect (children e)
    grow s = let s' = Set.union s (Set.fromList [ y | (y, z) <- lets, Set.member z s ]) in if Set.size s' == Set.size s then s else grow s'


-- | the field classes of a constructor leaf of a family (its clones `cs`): a struct field that some site binds to a captured reference
-- variable is a reference
demoteFields :: Set.Set (CloneId, Int, Int) -> [CloneId] -> Int -> [Class] -> [Class]
demoteFields reqs cs t fs
  | Set.null mine = fs
  | otherwise = [ if isStruct f && Set.member i mine then CRef else f | (i, f) <- zip [0 ..] fs ]
  where
    mine = Set.fromList [ i | (g, t', i) <- Set.toList reqs, t' == t, g `elem` cs ]
    isStruct c = case c of { CStruct _ -> True; _ -> False }
