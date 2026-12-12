{-# LANGUAGE LambdaCase #-}
-- | R24: values that read a cell. Ficus computes every top level value at the start of the program, Haskell when it is first used, so a
-- top level value that reads a cell would see what is in it before the command line is read.
--
-- `lateValues`: those that are the read itself (`unsafePerformIO (readIORef c)`); they become functions of (). `cellReaders`, a
-- report: every other top level value whose computation, at the start, may get to such a read through what it calls.
module T5.Cells (lateValues, cellReaders) where

import qualified Data.Map.Strict as Map
import qualified Data.Set as Set

import GHC.Hs
import GHC.Types.Name.Occurrence (occNameString)
import GHC.Types.Name.Reader (rdrNameOcc)
import GHC.Types.SrcLoc

import T5.Fic
import T5.Front
import T5.Generic


lateValues :: [HMod] -> Set.Set (String, String)
lateValues mods = Set.fromList
  [ (hmName m, occ n)
  | m <- mods, L _ (ValD _ FunBind { fun_id = n, fun_matches = mg }) <- hsmodDecls (hmAst m)
  , [L _ (Match { m_pats = [], m_grhss = g })] <- [unLoc (mg_alts mg)]
  , let names = foldTree (on (\(x :: HsExpr GhcPs) -> case x of { HsVar _ v -> [occ v]; _ -> [] })) g
  , "unsafePerformIO" `elem` names, "readIORef" `elem` names ]
  where occ = occNameString . rdrNameOcc . unLoc


-- | Of (module, name, has parameters, body), with the Ficus names of the modules: the values, and how each gets to a read.
cellReaders :: [(String, String, Bool, Exp)] -> [(String, String, [String])]
cellReaders fns =
  [ (m, n, way) | (m, n, False, b) <- fns, Just way <- [path Set.empty (atStart m b)] ]
  where
    bodies = Map.fromList [ ((m, n), (ps, b)) | (m, n, ps, b) <- fns ]
    -- a function that the computation mentions counts as called, with all of its body
    path seen = \case
      [] -> Nothing
      r : rs | snd r == "peek", fst r == "Kernel.IORef" -> Just []
             | Set.member r seen -> path seen rs
             | Just (ps, b) <- Map.lookup r bodies, Just w <- path (Set.insert r seen) (if ps then everything (fst r) b else atStart (fst r) b) -> Just ((fst r ++ "." ++ snd r) : w)
             | otherwise -> path (Set.insert r seen) rs
    everything m b = [ name m r | Var r <- universe b, not (isConName (refName r)) ]
    -- what is computed when the value is: not what is under a lambda, nor what runs when an action does
    atStart m = \case
      Lam _ _ -> []
      Var r | isConName (refName r) -> []
            | otherwise -> [name m r]
      Bind (Var c) a _ _ | refHome c `notElem` ["Maybe", "Result", "List", "T5.Maybe", "T5.Either", "T5.List", "T5.Identity"] -> name m c : atStart m a
      Let ds b -> concat [ atStart m (decBody d) | d <- ds, case d of { Fun _ _ (_ : _) _ -> False; _ -> True } ] ++ concat [ everything m x | Fun _ _ (_ : _) x <- ds ] ++ atStart m b
      e -> concatMap (atStart m) (children e)
    name m r = (if refHome r == "" then m else refHome r, refName r)
