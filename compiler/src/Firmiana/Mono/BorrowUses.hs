{-# OPTIONS_GHC -Wall #-}
{-# LANGUAGE PatternGuards #-}
module Firmiana.Mono.BorrowUses
  ( Uses(..)
  , usesOf
  , ownedNow
  , isOwned
  , usesOfOnly
  , viewExpr
  )
  where


-- CS-5 (docs/notes/CS-5.md): which variables an expression consumes (Firmiana.Mono.Borrow.ownedVars), in a form that is found once.
--
-- Only one thing in it changes while the borrow inference runs: whether the parameters of the program's functions are owned. An
-- argument that is not a plain variable is consumed, or evaluated into a temporary, either way; a variable `n` in the place of the
-- parameter i of the function c is consumed exactly when that parameter is owned. So the expression is walked once, to
--
--   usAlways   the variables that are consumed whatever is owned, and
--   usIf       (c, i, n): n is consumed when the parameter i of c is owned,
--
-- and a round of the inference reads the short list (`ownedNow`) instead of the body.


import qualified Data.List as List
import qualified Data.Map.Strict as Map
import qualified Data.Set as Set

import Firmiana.Mono.Class
import Firmiana.Mono.Free (refClass)
import Firmiana.Mono.Ir
import Firmiana.Mono.Kernel (kernelSig)


data Uses =
  Uses
    { usAlways :: Set.Set String
    , usIf :: [(CloneId, Int, String)]
    }


-- | the variables consumed, with the parameters owned as `clones` has them
ownedNow :: Map.Map CloneId MDef -> Uses -> Set.Set String
ownedNow clones (Uses always conds) =
  List.foldl' add always conds
  where
    add set (c, i, n) = if isOwned clones c i then Set.insert n set else set


isOwned :: Map.Map CloneId MDef -> CloneId -> Int -> Bool
isOwned clones c i =
  case Map.lookup c clones of
    Just d -> take 1 (drop i (paramOwns d)) == [Owned]
    Nothing -> False


-- | the uses of the variables of a set only
usesOfOnly :: Set.Set String -> Uses -> Uses
usesOfOnly names (Uses always conds) =
  Uses (Set.intersection always names) [ x | x@(_, _, n) <- conds, Set.member n names ]


-- | the uses in an owned position, by the conventions of the Rc pass. `clones`: kinds and parameters are read, the ownership is not
usesOf :: Map.Map CloneId MDef -> Map.Map CloneId [(String, Class)] -> MExpr -> Uses
usesOf clones caps e0 = owned e0 (Uses Set.empty [])
  where
    always n (Uses a cs) = Uses (Set.insert n a) cs
    ownedAll es us = List.foldl' (flip owned) us es
    owned e us =
      case mNode e of
        MLit _ -> us
        MLocal n -> if refClass (mRep e) then always n us else us
        MGlobal c -> capturedRefs c us
        MKernel _ _ -> us
        MCtor _ _ _ -> us
        MCall h args -> call h args us
        MLam _ b -> owned b us
        MIf bs f -> List.foldl' (\u (c, b) -> owned b (owned c u)) (owned f us) bs
        MLetVal _ v b -> owned b (owned v us)
        MSeq a b -> owned b (owned a us)
        MCase s bs -> ownedAll (map snd bs) (case mNode s of { MLocal _ -> us; _ -> owned s us })
        MAccess r _ _ -> borrowed r us
        MUpdate r fs -> ownedAll (map snd fs) (owned r us)
        MRecord fs -> ownedAll (map snd fs) us
        MTuple xs -> ownedAll xs us
        MList xs -> ownedAll xs us
        MDup _ b -> owned b us
        MDrop _ b -> owned b us
        MOwn b -> borrowed b us
        MUnpack _ _ _ b -> owned b us
        MSpec _ _ _ _ b -> owned b us
        MReuse _ _ b -> owned b us
        MFreeTok _ b -> owned b us
    -- an argument that is only looked at: a variable or a projection of one is used as it is, anything else is evaluated into a
    -- temporary that the call drops afterwards
    borrowed a us = if viewExpr clones a then us else owned a us
    capturedRefs c us =
      case Map.lookup c clones of
        Just d | mdKind d == Function -> List.foldl' (\u (n, cc) -> if refClass cc then always n u else u) us (Map.findWithDefault [] c caps)
        _ -> us
    call h args us =
      case mNode h of
        MKernel name key
          | name `elem` ["elm/core:Basics.and", "elm/core:Basics.or"] -> ownedAll args us
          | Just sigText <- kernelSig name key, length sigText == length args ->
              List.foldl' (\u (l, a) -> if l == 'o' && refClass (mRep a) then owned a u else borrowed a u) us (zip sigText args)
          | otherwise -> ownedAll args us
        MCtor _ _ _ -> ownedAll args us
        MGlobal c
          | Just d <- Map.lookup c clones, mdKind d == Function, length args == length (mdParams d) ->
              List.foldl' (argument c) us (zip [0 ..] (zip args (mdParams d)))
        _ -> ownedAll args (headUse h us)
    -- a view of the parameter's class: the variable is consumed when the parameter is owned, and nothing of a field or a static value
    argument c us (i, (a, (_, pc)))
      | refClass (mRep a) && mRep a == pc && viewExpr clones a =
          case mNode a of
            MLocal n -> us { usIf = (c, i, n) : usIf us }
            _ -> us
      | otherwise = owned a us
    headUse h us =
      case mNode h of
        MGlobal c | Just d <- Map.lookup c clones, mdKind d == Value -> us
                  | null (Map.findWithDefault [] c caps) -> us
        _ -> if refClass (mRep h) then borrowed h us else us


-- | an expression that only reads a variable or something static: usable in a borrowed position without a temporary
viewExpr :: Map.Map CloneId MDef -> MExpr -> Bool
viewExpr clones a =
  case mNode a of
    MLocal _ -> True
    MAccess r _ _ -> viewExpr clones r
    MLit _ -> True
    MCtor _ _ _ -> True
    MGlobal c -> maybe False ((== Value) . mdKind) (Map.lookup c clones)
    _ -> False
