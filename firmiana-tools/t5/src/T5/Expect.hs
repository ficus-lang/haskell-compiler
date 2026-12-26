-- | T5-EXPECT (decided rev 767): sidecar files of expectations, one per module, that the translator appends to the translated module.
--
-- A sidecar `expect/Compiler/Data/Index.expect` (the module's Firmiana name as a path) holds pragmas, in the form that the Firmiana test
-- mode will have in the source (`{-# EXPECT expr #-}`: a Bool expression, which may run over several lines), and comments (`--`
-- lines, and anything between pragmas):
--
-- >   {-# EXPECT toHuman first == 1 #-}
--
-- The translator adds to the module a value `expectCases : List ( String, Bool )` (the text of each expression and its value),
-- exported, after the last declaration. The expressions are inside the module, so they see its private names, and they may
-- use what the module imports. The Haskell sources are never touched: a re-translation keeps the sidecars.
module T5.Expect
  ( Expect(..)
  , parseExpect
  , appendExpect
  ) where

import Data.Char (isSpace)
import Data.List (intercalate, isPrefixOf)


newtype Expect = Expect [String]            -- ^ the expressions, as written (several lines joined with newlines)
  deriving (Eq, Show)


-- | The pragmas of a sidecar. A pragma that is not closed is an error.
parseExpect :: String -> Either String Expect
parseExpect = go []
  where
    go acc text = case breakOn "{-#" text of
      (_, "") -> Right (Expect (reverse acc))
      (before, rest)
        | inComment before -> go acc (drop 3 rest)
        | otherwise ->
            let body = drop 3 rest
                (word, afterWord) = span (not . isSpace) (dropWhile isSpace body)
            in if word /= "EXPECT" then Left ("unknown pragma `" ++ word ++ "`: only EXPECT is known")
               else case breakOn "#-}" afterWord of
                 (_, "") -> Left "an EXPECT pragma is not closed with #-}"
                 (expr, after) ->
                   let e = trim expr
                   in if null e then Left "an EXPECT pragma holds no expression" else go (e : acc) (drop 3 after)
    -- the last line before the pragma starts with `--`: the pragma is in a comment
    inComment before = "--" `isPrefixOf` dropWhile isSpace (lastLine before)
    lastLine = reverse . takeWhile (/= '\n') . reverse
    trim = dropWhile isSpace . reverse . dropWhile isSpace . reverse


breakOn :: String -> String -> (String, String)
breakOn pat = go []
  where
    go acc s | pat `isPrefixOf` s = (reverse acc, s)
    go acc (c : cs) = go (c : acc) cs
    go acc [] = (reverse acc, "")


-- | The module text (header with a list of exports, as t5 writes it) with `expectCases` added to the exports and after the
-- declarations. No pragmas: the text is unchanged.
appendExpect :: String -> String -> Expect -> Either String String
appendExpect _ text (Expect []) = Right text
appendExpect source text (Expect es) =
  case breakOn "\n    )\n" text of
    (_, "") -> Left "no end of the export list (a line with only `    )`) in the translated module"
    (before, rest) -> Right (before ++ "\n    , expectCases" ++ rest ++ block)
  where
    block = concat
      [ "\n\n-- T5-EXPECT: ", show (length es), " expectations from ", source, "\n\n"
      , "expectCases : List ( String, Bool )\nexpectCases =\n    [ "
      , intercalate "\n    , " (map entry es)
      , "\n    ]\n" ]
    entry e = "( " ++ show' (unwords (words e)) ++ "\n      , " ++ intercalate "\n        " (lines e) ++ "\n      )"
    -- a Firmiana string literal: only the backslash and the double quote need an escape in text of this kind
    show' s = "\"" ++ concatMap (\c -> case c of { '\\' -> "\\\\"; '"' -> "\\\""; _ -> [c] }) s ++ "\""
