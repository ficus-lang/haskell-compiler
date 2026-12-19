module Lsp.Hints
  ( hints
  , Insertion(..)
  , insertions
  )
  where

-- L2b (docs/notes/L2b.md): the "no type annotation" hints of a module and the text that "Add type annotation" inserts, from its
-- index. Pure; Lsp.Rules makes the JSON.

import qualified Data.List as List

import Lsp.Index (Index(..), Range(..))


hints :: Index -> [(Range, [Char])]
hints (Index _ _ _ _ missing _) =
  [ (range, "`" ++ name ++ "` has no type annotation.") | (name, range, _) <- missing ]


-- | the text to put at the start of a line (from 0)
data Insertion =
  Insertion Int [Char]


-- | for the definitions whose name is on a line from `first` to `final` (from 0) and is the first thing there
insertions :: Index -> Int -> Int -> [Insertion]
insertions (Index _ source _ _ missing _) first final =
  let
    sourceLines = List.lines source
    ending = if '\r' `elem` source then "\r\n" else "\n"
    one (_, Range row col _ _, annotation) =
      case (annotation, drop (row - 1) sourceLines) of
        (Just text, line : _)
          | row - 1 >= first && row - 1 <= final && all (== ' ') (take (col - 1) line) ->
              let indent = take (col - 1) line in
              [ Insertion (row - 1) (concat [ indent ++ part ++ ending | part <- List.lines text ]) ]
        _ -> []
  in
  concatMap one missing
