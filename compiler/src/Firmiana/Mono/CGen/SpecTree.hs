{-# OPTIONS_GHC -Wall #-}
module Firmiana.Mono.CGen.SpecTree
  ( specChain
  )
  where


-- Firmiana.Mono.CGen, REUSE-2 slice 2a: the C of a chain of drop specializations (Firmiana.Mono.ReuseTree: the cells of a nested pattern).
--
-- `MSpec root .. (MSpec _ctA .. (MSpec _ctB .. body))`, where each inner node specializes a variable that a node before it gives a
-- count to, is written as nested tests:
--
--     if (root->rc == 1) {
--       drop the reference fields of root that nobody takes; tok0 = root;
--       if (ctA->rc == 1) { the same for ctA; tokA = ctA; } else { dup the variables of ctA (and of the cells below it); lose one; }
--     } else {
--       dup the variables of root and of every cell below it; root loses one;
--     }
--
-- One `MSpec` after the other (`specCode`) means the same: a shared root gives `_ctA` a count, which makes `_ctA` shared, whose
-- own node then gives its variables their counts and takes the count of `_ctA` back. The nested form leaves that count, its
-- test and its return out. In an MT program a cell on the shared path may be held by another domain (a flagged count): "lose
-- one" is `fmn_drop_shared`, the full release of such a count, which frees the cell when this was its last holder, after the
-- variables taken from it got counts of their own (the same step as in S4, runtime/fmn_mt_count.h).


import Control.Monad (forM, forM_)
import Control.Monad.State.Strict (gets)
import Firmiana.Mono.Class
import Firmiana.Mono.Ir
import Firmiana.Mono.Layout
import Firmiana.Mono.ReuseTree (treesOn)

import Firmiana.Mono.CGen.Base (G(..), CG, emit, indented, declare, local)
import Firmiana.Mono.CGen.Values (specCode, dupVars')
import qualified Firmiana.Mono.MtMode as MtMode


-- one drop specialization: the variable, the classes of its cell's fields, the variables that take a field, the token
data Sp = Sp String [Class] [(String, Class, Int)] (Maybe String)


spVar :: Sp -> String
spVar (Sp s _ _ _) = s


spTakes :: Sp -> [(String, Class, Int)]
spTakes (Sp _ _ bs _) = bs


-- | the statements of the drop specialization of `s` and of the specializations that follow it in `body` for variables it (or
-- one of them) gives a count to; the result is what is left of `body`
specChain :: String -> [Class] -> [(String, Class, Int)] -> Maybe String -> MExpr -> CG MExpr
specChain s fcs bs mt body =
  let (inner, rest) = if treesOn () then chainOf [ v | (v, _, _) <- bs ] body else ([], body)
  in
  if null inner
    then do { specCode s fcs bs mt; return body }
    else do { treeCode (Sp s fcs bs mt) inner; return rest }


chainOf :: [String] -> MExpr -> ([Sp], MExpr)
chainOf names e =
  case mNode e of
    MSpec s fcs bs mt b ->
      if s `elem` names
        then
          let (more, rest) = chainOf (names ++ [ v | (v, _, _) <- bs ]) b
          in (Sp s fcs bs mt : more, rest)
        else ([], e)
    _ -> ([], e)


treeCode :: Sp -> [Sp] -> CG ()
treeCode root inner =
  do  mtOn <- gets gMt
      -- every token is declared before the first test: an inner one is set inside the block of its parent's test
      toks <- forM (root : inner) $ \(Sp s _ _ mt) ->
        do  token <- mapM declare mt
            forM_ token (\t -> emit ("fmn_ref " ++ t ++ " = NULL; (void)" ++ t ++ ";"))
            return (s, token)
      nodeCode mtOn toks root
  where
    kidsOf sp = [ k | k <- inner, spVar k `elem` [ v | (v, _, _) <- spTakes sp ] ]
    -- the variables that take a count from the cell or from a cell below it (not the names of the cells themselves)
    below sp = concat [ case [ k | k <- inner, spVar k == v ] of { k : _ -> below k; [] -> [(v, c)] } | (v, c, _) <- spTakes sp ]
    nodeCode mtOn toks sp@(Sp s fcs bs _)
      | isWide fcs =       -- as in `specCode`
          do  forM_ (below sp) (\(v, c) -> local v >>= dupVars' c)
              local s >>= \x -> emit ("fmn_drop(" ++ x ++ ");")
      | otherwise =
      do  x <- local s
          let cell = "((" ++ objType fcs ++ " *)(" ++ x ++ "))"
              moved = [ i | (_, _, i) <- bs ]
          emit ("if (" ++ MtMode.rcIsOne mtOn x ++ ") {")
          indented $
            do  forM_ [ i | (i, CRef) <- zip [0 :: Int ..] fcs, i `notElem` moved ] (\i -> emit ("fmn_drop(" ++ fieldRead classType fcs i cell ++ ");"))
                case concat [ maybe [] (\t -> [t]) token | (n, token) <- toks, n == s ] of
                  t : _ -> emit (t ++ " = " ++ x ++ ";")
                  [] -> emit ("fmn_free_obj(" ++ x ++ ");")
                mapM_ (nodeCode mtOn toks) (kidsOf sp)
          emit "} else {"
          indented $
            do  forM_ (below sp) (\(v, c) -> local v >>= dupVars' c)
                emit ("fmn_drop_shared(" ++ x ++ ");")
          emit "}"
