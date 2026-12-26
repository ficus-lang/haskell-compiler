{-# OPTIONS_GHC -Wall #-}
{-# LANGUAGE PatternGuards #-}
module Firmiana.Mono.ReuseYield
  ( freshClones
  , holdFresh
  , release
  , placeYield
  )
  where


-- REUSE-2, slice 2c (a): a reuse token yields to the cell of a call result that is always unique (docs/notes/REUSE-2-REVIEW.md, the lisp
-- loss).
--
--     evalForm form env = case form of
--       Symbol name -> case HashMap.get name env of
--         Just value -> Ok value
--
-- The token of `form` is placed when the outer match is reached, so before the inner match has one, and it took `Ok value`: a cell
-- that may be shared (then the token is empty and `Ok` is allocated) in the place of the `Just`, which `HashMap.get` has just built
-- and nobody else can hold. The `Just` was freed.
--
-- A clone is FRESH when each of its results is an object it builds there: a constructor application, a cons, a constructor without
-- arguments, or the result of a tail call of a fresh clone (`freshClones`, a greatest fixed point over the bodies). Before a token
-- is placed in a branch, `holdFresh` gives every case on the result of a fresh clone (or on a constructor application), inside the
-- branch, its own token first, under the name `heldName`: exactly the application that the Rc pass will give it when it gets there.
-- `placeFor` steps over an application that has a token, so the outer token takes another one or none; then `release` takes the held
-- marks out again. An inner case comes before the one around it, as each of them yields too.
--
-- Only the choice between two tokens changes, never a count: Firmiana.Mono.RcCheck sees the result like any other placement.
-- `FIRMIANA_NO_REUSE_YIELD=1` gives the C of before (and so does FIRMIANA_NO_REUSE_TREES=1, the S4 of before).


import qualified Data.Map.Strict as Map
import Data.Maybe (isJust)
import qualified Data.Set as Set
import Firmiana.DevBuild (production)
import Firmiana.Mono.Class
import Firmiana.Mono.Free (freeVars, patBinders)
import Firmiana.Mono.Ir
import Firmiana.Mono.IterState (mapNode)
import Firmiana.Mono.Keep (cellOfVars, keepCell, keepOn)
import Firmiana.Mono.Layout (objSizeClass)
import Firmiana.Mono.Reuse (Cell, appCell, placeToken)
import Firmiana.Mono.ReuseTree (cellArgs, placeFor, planTree, treesOn)
import System.Environment (lookupEnv)
import System.IO.Unsafe (unsafePerformIO)


yieldOn :: () -> Bool
yieldOn () =
  treesOn () && production () && yieldOnEnv


{-# NOINLINE yieldOnEnv #-}
yieldOnEnv :: Bool
yieldOnEnv = unsafePerformIO (fmap (/= Just "1") (lookupEnv "FIRMIANA_NO_REUSE_YIELD"))


-- | the clones whose result is always a new object (or a constructor without arguments); empty when the rule is off
freshClones :: [MDef] -> Set.Set CloneId
freshClones clones =
  if yieldOn () then shrink (Map.keysSet needs) else Set.empty
  where
    byId = Map.fromList [ (mdClone d, d) | d <- clones ]
    -- the clones whose freshness each candidate needs
    needs = Map.fromList [ (mdClone d, cs) | d <- clones, mdKind d == Function, mdResult d == CRef, Just b <- [mdBody d], Just cs <- [results b] ]
    shrink set =
      let set' = Set.filter (\c -> all (`Set.member` set) (Map.findWithDefault [] c needs)) set
      in if Set.size set' == Set.size set then set else shrink set'
    -- the clones called in tail position; Nothing when a result is something else than a new object
    results :: MExpr -> Maybe [CloneId]
    results e =
      case mNode e of
        MIf bs f -> fmap concat (mapM results (f : map snd bs))
        MCase _ bs -> fmap concat (mapM (results . snd) bs)
        MLetVal _ _ b -> results b
        MSeq _ b -> results b
        MCtor _ _ _ -> Just []
        MList _ -> Just []
        MCall h args
          | isJust (appCell e) -> Just []
          | MGlobal c <- mNode h, Just d <- Map.lookup c byId, mdKind d == Function, length args == length (mdParams d) -> Just [c]
        _ -> Nothing


-- | is the value of the expression an object that nothing else holds?
isFresh :: Set.Set CloneId -> MExpr -> Bool
isFresh fresh e =
  mRep e == CRef &&
  case mNode e of
    MCall h _ | MGlobal c <- mNode h -> Set.member c fresh
    _ -> isJust (appCell e)


heldName :: String
heldName = "_held"


-- | the expression with the tokens of the cases on fresh results in it placed, as `heldName`
holdFresh :: Set.Set CloneId -> Map.Map CloneId [(String, Class)] -> MExpr -> MExpr
holdFresh fresh caps e0 = if yieldOn () && hasCase e0 then go Set.empty e0 else e0
  where
    hasCase e = case mNode e of { MCase _ _ -> True; _ -> any hasCase (children e) }
    -- `names`: the variables that a `let` binds to a fresh result
    go :: Set.Set String -> MExpr -> MExpr
    go names e =
      case mNode e of
        MLetVal n v b -> e { mNode = MLetVal n (go names v) (go (if isFresh fresh v then Set.insert n names else Set.delete n names) b) }
        MCase s bs -> e { mNode = MCase (go names s) [ (p, hold names s p (go (foldr (Set.delete . fst) names (patBinders p)) b)) | (p, b) <- bs ] }
        node -> e { mNode = mapNode (go names) node }
    hold names s p b =
      case mNode s of
        MLocal n -> if Set.member n names && not (Map.member n (freeVars caps b)) then holdCell p b else b
        _ -> if isFresh fresh s then holdCell p b else b
    holdCell p b =
      case cellArgs p of
        Just (fcs, _)
          | Just k <- objSizeClass fcs, Just b' <- placeFor (keepCell p) heldName k b
          , isJust (planTree False (Map.keysSet (freeVars caps b)) 0 "" p b) -> b'
        _ -> b


-- | the expression without the held tokens
release :: MExpr -> MExpr
release e =
  if not (yieldOn ()) then e else
  case mNode e of
    MReuse t _ x | t == heldName -> release x
    MFreeTok t x | t == heldName -> release x
    node -> e { mNode = mapNode release node }


-- | `Firmiana.Mono.Reuse.placeToken` for a token that yields (the late specialization, S6)
placeYield :: Set.Set CloneId -> Map.Map CloneId [(String, Class)] -> Cell -> String -> Int -> MExpr -> Maybe MExpr
placeYield fresh caps cell tok k e =
  let held = holdFresh fresh caps e
  in if keepOn () || (yieldOn () && hasHeld held) then fmap release (placeFor (Just (cellOfVars cell)) tok k held) else placeToken tok k e
  where
    hasHeld x = case mNode x of { MReuse t _ _ | t == heldName -> True; _ -> any hasHeld (children x) }
