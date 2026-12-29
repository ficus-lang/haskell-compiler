{-# OPTIONS_GHC -Wall #-}
{-# LANGUAGE PatternGuards #-}
module Firmiana.Mono.Rc.MutateSplit
  ( rcMutateSplit
  )
  where


import Control.Monad.State.Strict (State, get, put, runState)
import qualified Data.List as List
import Firmiana.Mono.Class
import Firmiana.Mono.Free (refClass)
import Firmiana.Mono.Ir
import Firmiana.Mono.Rc.Base (leafRange)
import Firmiana.Mono.Rc.Owners (Around, aroundBody, descendOwners, namesUsed, ownerLives, ownersOf, usedNext)


-- | E1p fault injection (`FIRMIANA_RC_MUTATE=pK`): the K-th fault at a split site (an `MUnpack` of a split: its case binds `_sp` variables),
-- which the checker must reject. Per site, in this order:
--   1. a field dropped twice: the first variable that takes leaves is dropped at the start of the unpack's body (and still used there);
--   2. the drop of an unused field skipped: a reference field the split does not bind is taken by a variable nothing uses (a leak);
--      only where the struct has such a field;
--   3. a field moved and also read: the body first reads a reference field of the struct itself, which the unpack has consumed. No fault, so
--      no site, when the struct is a view whose owner is still alive there (it needs no count to be read: recNames in reuserev).
rcMutateSplit :: Int -> MProgram -> Maybe MProgram
rcMutateSplit n program =
  let (clones', total) = runState (mapM mutDef (mpClones program)) 0
  in if total > n then Just program { mpClones = clones' } else Nothing
  where
    hit :: State Int Bool
    hit = do { k <- get; put (k + 1); return (k == n) }
    mutDef d =
      case mdBody d of
        Nothing -> return d
        Just b -> do { b' <- mut (aroundBody owners d) b; return d { mdBody = Just b' } }
    owners = ownersOf program
    isSplit fs = not (null fs) && all (\(_, v, _) -> "_sp" `List.isPrefixOf` v) fs
    mut :: Around -> MExpr -> State Int MExpr
    mut around e =
      case mNode e of
        MCase _ [(p@(MPat pc (PRecord fs)), MExpr bc (MUnpack s c@(CStruct cfs) bs b))] | isSplit fs ->
          do  MExpr _ whole <- descendOwners owners mut around e
              let (sc', b1) = case whole of { MCase x [(_, MExpr _ (MUnpack _ _ _ y))] -> (x, y); _ -> error "MutateSplit: the case is one branch with an unpack" }
              let refFields = [ (i, fc) | (i, fc) <- zip [0 :: Int ..] cfs, refClass fc ]
                  unbound = [ (i, fc) | (i, fc) <- refFields, i `notElem` [ j | (j, _, _) <- fs ] ]
              m1 <- case bs of { (v, vc, _) : _ -> fmap (\h -> if h then Just (bs, fs, MExpr bc (MDrop [(v, vc)] b1)) else Nothing) hit; [] -> return Nothing }
              m2 <- case unbound of
                      (i, fc) : _ -> fmap (\h -> if h then Just (bs ++ [("_spmut", fc, leafRange cfs i)], fs ++ [(i, "_spmut", fc)], b1) else Nothing) hit
                      [] -> return Nothing
              m3 <- case refFields of
                      (i, fc) : _ | not (ownerLives (usedNext (namesUsed owners b) around) s) ->
                        fmap (\h -> if h then Just (bs, fs, MExpr bc (MLetVal "_spmut" (MExpr fc (MOwn (MExpr fc (MAccess (MExpr c (MLocal s)) "f" i))))
                                                                     (MExpr bc (MDrop [("_spmut", fc)] b1))))
                                    else Nothing) hit
                      _ -> return Nothing
              let (bs', fs', b') = case (m1, m2, m3) of
                    (Just r, _, _) -> r
                    (_, Just r, _) -> r
                    (_, _, Just r) -> r
                    _ -> (bs, fs, b1)
              return e { mNode = MCase sc' [(p { mpNode = PRecord fs', mpRep = pc }, MExpr bc (MUnpack s c bs' b'))] }
        _ -> descendOwners owners mut around e
