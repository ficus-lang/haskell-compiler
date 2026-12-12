{-# LANGUAGE OverloadedStrings, PatternGuards #-}
-- | ERR-7 (elm/compiler#2092): a syntax error at a character that an editor does not show (a form feed, a no-break space,
-- a zero width space) used to get the generic report of the context, which shows a line that looks right. Name the character.
module Reporting.Error.OddChar
  ( explain
  )
  where


import qualified Data.Char as Char
import qualified Numeric

import qualified Reporting.Annotation as A
import qualified Reporting.Doc as D
import qualified Reporting.Render.Code as Code
import qualified Reporting.Report as Report



explain :: Code.Source -> Report.Report -> Report.Report
explain source report@(Report.Report _ region@(A.Region start _) _ _) =
  case Code.charAt source start of
    Just char | Just name <- describe char ->
      Report.Report "INVISIBLE CHARACTER" region [] $
        Code.toSnippet source region Nothing
          ( D.reflow
              "I got stuck at a character that your editor may not show:"
          , D.stack
              [ D.reflow $
                  "It is " ++ codePoint char ++ " (" ++ name ++ "). Replace it with an ordinary space, or delete it."
              , D.toSimpleNote
                  "Characters like this often come along when code is copied from a web page or a document."
              ]
          )

    _ ->
      report


codePoint :: Char -> String
codePoint char =
  let hex = map Char.toUpper (Numeric.showHex (Char.ord char) "")
  in "U+" ++ replicate (4 - length hex) '0' ++ hex


-- | Nothing for the characters that the parser reads or reports itself (tab, line feed, carriage return) and for visible ones
describe :: Char -> Maybe String
describe char =
  case char of
    '\t'     -> Nothing
    '\n'     -> Nothing
    '\r'     -> Nothing
    '\f'     -> Just "a form feed"
    '\v'     -> Just "a vertical tab"
    '\x00A0' -> Just "a no-break space"
    '\x00AD' -> Just "a soft hyphen"
    '\x200B' -> Just "a zero width space"
    '\x200C' -> Just "a zero width non-joiner"
    '\x200D' -> Just "a zero width joiner"
    '\x2028' -> Just "a line separator"
    '\x2029' -> Just "a paragraph separator"
    '\x3000' -> Just "an ideographic space"
    '\xFEFF' -> Just "a byte order mark"
    _
      | Char.isControl char                  -> Just "a control character"
      | Char.generalCategory char == Char.Space, char /= ' '  -> Just "a special space"
      | Char.generalCategory char == Char.Format -> Just "an invisible formatting mark"
      | otherwise                            -> Nothing
