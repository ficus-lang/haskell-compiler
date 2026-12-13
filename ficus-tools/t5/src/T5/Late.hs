{-# LANGUAGE LambdaCase #-}
-- | R24: top level values that are the read of a cell itself (`unsafePerformIO (readIORef c)`). They become functions of (), or they
-- would be read at the start of the program (see T5.Cells).
module T5.Late (lateValues) where

import qualified Data.Set as Set

import GHC.Hs
import GHC.Types.Name.Occurrence (occNameString)
import GHC.Types.Name.Reader (rdrNameOcc)
import GHC.Types.SrcLoc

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
