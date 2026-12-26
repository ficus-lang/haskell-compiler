{-# OPTIONS_GHC -Wall #-}
{-# LANGUAGE PatternGuards #-}
module Firmiana.Mono.BorrowFacts
  ( Rules(..)
  , Facts
  , factsOf
  , selfCall
  , consumed
  )
  where


-- CS-5 (docs/notes/CS-5.md): what the rules of Firmiana.Mono.Borrow read in one body, found once, before the rounds of the inference.
--
-- The rules ask whether a parameter, or a part of it, is consumed: by the body, by the arm of a match, on a path that also hands a part
-- to a recursion. The places are fixed, and only the ownership of the parameters of the functions called there is not
-- (Firmiana.Mono.BorrowUses). So a body becomes: its uses; for each parameter of the projection rule the uses of its parts; and for each
-- parameter of the hybrid rule the paths (`Path`), with the uses at their nodes.


import qualified Data.List as List
import qualified Data.Map.Strict as Map
import qualified Data.Set as Set

import Firmiana.Mono.BorrowPath (Path, pathHolds, pathOf)
import Firmiana.Mono.BorrowUses
import Firmiana.Mono.Free
import Firmiana.Mono.Ir


data Rules =
  Rules
    { ruUses :: MExpr -> Uses                 -- Firmiana.Mono.Borrow.ownedUses
    , ruProj :: Bool                          -- the full projection rule (an experiment)
    , ruHybrid :: Set.Set String              -- the parameters that the hybrid rule may own
    , ruHanded :: MExpr -> Set.Set String     -- the variables that an expression gives to a recursion
    }


data Facts =
  Facts
    { faUses :: Uses
    , faProj :: Bool
    , faParts :: Map.Map String Uses          -- parameter -> the uses of the pattern variables taken from it, in their arms
    , faPaths :: Map.Map String Path          -- parameter of the hybrid rule -> the paths of the body
    , selfCall :: Bool                        -- the body names the function itself
    }


factsOf :: Rules -> MDef -> MExpr -> Facts
factsOf rules d body =
  Facts (ruUses rules body) (ruProj rules) parts paths (mdClone d `elem` exprRefs body)
  where
    params = map fst (mdParams d)
    asked = if ruProj rules then Set.fromList params else ruHybrid rules
    parts = if Set.null asked then Map.empty else partUses (ruUses rules) asked (Map.fromList [ (n, n) | n <- params ]) body Map.empty
    paths = Map.fromList [ (q, pathOf (ruUses rules) (ruHanded rules) body q) | q <- Set.toList (ruHybrid rules), Map.member q parts ]


-- | the uses of the variables that a match on a parameter of `asked`, or on a part of one, binds: in the arm of the match
partUses :: (MExpr -> Uses) -> Set.Set String -> Map.Map String String -> MExpr -> Map.Map String Uses -> Map.Map String Uses
partUses usesIn asked = go
  where
    go env e acc =
      case mNode e of
        MCase s bs
          | MLocal n <- mNode s, Just q <- Map.lookup n env ->
              List.foldl' (\m (p, b) ->
                             let vs = map fst (patBinders p)
                                 m' = if null vs || not (Set.member q asked) then m else addUses q (usesOfOnly (Set.fromList vs) (usesIn b)) m
                             in go (foldr (\v x -> Map.insert v q x) env vs) b m')
                          acc bs
        _ -> List.foldl' (\m x -> go env x m) acc (children e)
    addUses q us m
      | Set.null (usAlways us) && null (usIf us) = m
      | otherwise =
          case Map.lookup q m of
            Nothing -> Map.insert q us m
            Just old -> Map.insert q (Uses (Set.union (usAlways us) (usAlways old)) (usIf us ++ usIf old)) m


-- | the variables that the rules consume, with the ownership as `clones` has it; of the parameters only those in `open` are asked for
consumed :: Map.Map CloneId MDef -> Bool -> Set.Set String -> Facts -> Set.Set String
consumed clones onPath open facts =
  Set.union (ownedNow clones (faUses facts)) (Set.fromList [ q | (q, us) <- Map.toList (faParts facts), Set.member q open, holds q us ])
  where
    used us = not (Set.null (usAlways us)) || or [ isOwned clones c i | (c, i, _) <- usIf us ]
    holds q us =
      used us && (faProj facts ||
                  case Map.lookup q (faPaths facts) of
                    Just path -> not onPath || pathHolds used path
                    Nothing -> False)
