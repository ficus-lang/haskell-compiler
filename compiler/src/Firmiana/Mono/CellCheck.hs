{-# OPTIONS_GHC -Wall #-}
{-# LANGUAGE PatternGuards #-}
module Firmiana.Mono.CellCheck
  ( cellsOfPat
  )
  where


-- REUSE-2, slice 2a: what Firmiana.Mono.RcCheck knows of the cells of a case branch, computed here from the branch's pattern alone
-- (nothing of Firmiana.Mono.ReuseTree, which decides for the pass).
--
-- The root of a constructor or `::` pattern is a cell: its variables are the arguments that are variables. An argument
-- `(inner pattern) as _ct<N>` at a reference field, where the inner pattern is again a constructor (with arguments) or `::`
-- pattern, is a NAMED INNER CELL: the name is a variable of the outer cell (a reference, at that field) and has a cell of its own.
-- Every other argument (a test, a pattern without that name) gives the cell no variable, so a drop specialization can take
-- nothing through it: a variable bound there stays a view of the scrutinee, and the checker refuses its use once the
-- scrutinee is consumed.
--
-- With that, the rules of S4 for one `MSpec` are the rules of a tree: the `MSpec` of an inner cell consumes the count its
-- name got from the `MSpec` of its parent, each of its variables must be a variable of ITS cell at the field the pattern says,
-- and its token has the size class of its cell and is consumed once on every path.


import qualified Data.List as List
import Firmiana.Mono.Class
import Firmiana.Mono.Ir
import Firmiana.Mono.Reuse (Cell(..))


-- | the cell of the root of a pattern, and the cells of its named inner cells
cellsOfPat :: MPat -> (Maybe Cell, [(String, Cell)])
cellsOfPat p =
  case cellAt p of
    Nothing -> (Nothing, [])
    Just (cell, inner) -> (Just cell, inner)


cellAt :: MPat -> Maybe (Cell, [(String, Cell)])
cellAt (MPat _ node) =
  case node of
    PCtor _ _ ps | not (null ps) -> Just (build (map (boxedField . mpRep) ps) ps)
    PCons h t -> Just (build [boxedField (mpRep h), CRef] [h, t])
    _ -> Nothing
  where
    build fcs ps =
      let parts = [ fieldOf i fc q | (i, fc, q) <- zip3 [0 :: Int ..] fcs ps ]
      in (Cell fcs (concatMap fst parts), concatMap snd parts)


-- a struct field of a heap object is a reference to its box
boxedField :: Class -> Class
boxedField c = case c of { CStruct _ -> CRef; _ -> c }


-- the variables an argument at field i gives its cell, and the named cells in it
fieldOf :: Int -> Class -> MPat -> ([(Int, String, Class)], [(String, Cell)])
fieldOf i fc q =
  case mpNode q of
    PVar v -> ([(i, v, mpRep q)], [])
    PAlias q1 n
      | List.isPrefixOf "_ct" n, fc == CRef, mpRep q == CRef, Just (cell, inner) <- cellAt q1 -> ([(i, n, CRef)], (n, cell) : inner)
      | otherwise -> fieldOf i fc q1
    _ -> ([], [])
