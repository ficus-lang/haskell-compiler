{-# OPTIONS_GHC -Wall #-}
module Firmiana.Mono.KnownScope
  ( bindCaptured
  , ownerIn
  )
  where

-- KNOWN-OWN (docs/notes/KNOWN-OWN.md): the two places where the Known pass lost the scope of a lifted clone. A lifted clone finds its
-- captured variables by name where it is referred to, so a variable that is replaced by its value must stay bound when a lifted clone
-- captures it, and a copy of a lifted clone must name the copy that binds them as its owner.

import qualified Data.Map.Strict as Map
import qualified Data.Set as Set

import Firmiana.Mono.Class
import Firmiana.Mono.Ir


-- | `body`, in which these variables were replaced by their atoms, with a `let` for each one that a lifted clone it refers to captures
bindCaptured :: Map.Map CloneId [(String, Class)] -> [(String, MExpr)] -> MExpr -> MExpr
bindCaptured caps atoms body =
  if null atoms then body else foldr bind body [ (n, a) | (n, a) <- atoms, Set.member n captured ]
  where
    captured = Set.fromList [ n | r <- exprRefs body, (n, _) <- Map.findWithDefault [] r caps ]
    bind (n, a) b = MExpr (mRep b) (MLetVal n a b)


-- | the owner of a copy whose original was lifted out of `o`: the copy of the nearest owner that was copied too. An owner that is not in
-- the family is one that an earlier pass wrote out in its own owner (InlineMatch: the function given to `Maybe.map`)
ownerIn :: Map.Map CloneId MDef -> CloneId -> CloneId -> Map.Map CloneId CloneId -> CloneId -> CloneId
ownerIn byId root newOwner copies = go (20 :: Int)
  where
    go n o
      | o == root = newOwner
      | otherwise =
          case Map.lookup o copies of
            Just c -> c
            Nothing | n > 0 -> maybe newOwner (go (n - 1)) (Map.lookup o byId >>= mdLifted)
                    | otherwise -> newOwner
