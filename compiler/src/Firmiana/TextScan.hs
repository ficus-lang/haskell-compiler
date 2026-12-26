module Firmiana.TextScan
  ( splitOn
  , replaceAll
  , breakOnce
  )
  where

-- T5-E1: scans of long texts (the generated C, the runtime and JavaScript templates) that the port runs on its String kernels.
-- A String of Firmiana is not a list: t5 turns a scan written as a list recursion (`c : rest -> ... go rest`) into String.uncons,
-- which copies the rest at each character, quadratic in the length of the text. t5 does not translate this module: by hand,
-- firmiana-tools/t5/kernel/Compiler/Firmiana/TextScan.fmn gives the same functions over String.split and String.replace.

import qualified Data.List as List


-- | the pieces of a text between the occurrences of a separator, from the left, without overlap (Data.Text.splitOn and Elm's
-- String.split); an empty separator is a bug of the caller
splitOn :: String -> String -> [String]
splitOn sep text =
  if null sep then error "Firmiana.TextScan.splitOn: an empty separator" else go [] [] text
  where
    go pieces acc rest =
      case List.stripPrefix sep rest of
        Just after -> go (reverse acc : pieces) [] after
        Nothing ->
          case rest of
            c : more -> go pieces (c : acc) more
            [] -> reverse (reverse acc : pieces)


-- | every occurrence of `old`, from the left and without overlap, replaced by `new` (Elm's String.replace)
replaceAll :: String -> String -> String -> String
replaceAll old new text =
  List.intercalate new (splitOn old text)


-- | the text before and after the first occurrence of `pat`; Nothing when there is none (Data.List.Utils.breakOn); an empty `pat`
-- occurs at the start
breakOnce :: String -> String -> Maybe (String, String)
breakOnce pat text =
  if null pat then Just ("", text) else go "" text
  where
    go acc r
      | pat `List.isPrefixOf` r = Just (reverse acc, drop (length pat) r)
      | otherwise = case r of { [] -> Nothing; c : r' -> go (c : acc) r' }
