module Lsp.Hints
  ( hints
  , Insertion(..)
  , insertions
  )
  where

-- L2b (docs/notes/L2b.md): the "no type annotation" hints of a module and the text that "Add type annotation" inserts, from its
-- index. Pure; Lsp.Rules makes the JSON.
--
-- L5 (docs/notes/L5.md): both are of the text the user has (the open buffer), not only of the indexed one. A definition whose
-- lines are the same in both (Query.mapLine) moves to its line in the buffer; one that the buffer has with an annotation
-- (`typed`: name and row from 1, from the buffer's parse) has no hint and no action; one whose lines were edited has neither
-- until the next check.

import qualified Data.List as List

import Lsp.Index (Index(..), Range(..))
import qualified Lsp.Query as Query


-- | the name, its range in the buffer and the message
hints :: Index -> [Char] -> [([Char], Int)] -> [([Char], Range, [Char])]
hints (Index _ source _ _ missing _) buffer typed =
  [ (name, Range (at + 1) sc (at + 1 + er - sr) ec, "`" ++ name ++ "` has no type annotation.")
  | (name, Range sr sc er ec, _) <- missing
  , Just at <- [ placed source buffer typed name sr sc ]
  ]


-- | the line (from 0) of the buffer where the definition named at row and column (from 1) of the indexed text is, unchanged and
-- without annotation
placed :: [Char] -> [Char] -> [([Char], Int)] -> [Char] -> Int -> Int -> Maybe Int
placed source buffer typed name row col =
  case Query.mapLine source buffer (row - 1) of
    Just at ->
      if notElem (name, at + 1) typed && definition (List.lines source) (row - 1) col == definition (List.lines buffer) at col
        then Just at
        else Nothing

    Nothing ->
      Nothing


-- | the lines of the definition whose name is at the line (from 0) and column (from 1): that line and the blank or more indented
-- ones below it, without the blank ones at its end
definition :: [[Char]] -> Int -> Int -> [[Char]]
definition sourceLines line col =
  case drop line sourceLines of
    first : rest ->
      let
        clean = filter (/= '\r')
        inside l = all (== ' ') (clean l) || all (== ' ') (take col (clean l))
        body = map clean (takeWhile inside rest)
      in
      clean first : reverse (dropWhile (all (== ' ')) (reverse body))

    [] ->
      []


-- | the text to put at the start of a line (from 0)
data Insertion =
  Insertion Int [Char]


-- | for the definitions whose name is on a line of the buffer from `first` to `final` (from 0) and is the first thing there
insertions :: Index -> [Char] -> [([Char], Int)] -> Int -> Int -> [Insertion]
insertions (Index _ source _ _ missing _) buffer typed first final =
  let
    bufferLines = List.lines buffer
    ending = if '\r' `elem` buffer then "\r\n" else "\n"
    one (name, Range row col _ _, annotation) =
      case (annotation, placed source buffer typed name row col) of
        (Just text, Just at) ->
          case drop at bufferLines of
            line : _ | at >= first && at <= final && all (== ' ') (take (col - 1) line) ->
              let indent = take (col - 1) line in
              [ Insertion at (concat [ indent ++ part ++ ending | part <- List.lines text ]) ]
            _ -> []
        _ -> []
  in
  concatMap one missing
