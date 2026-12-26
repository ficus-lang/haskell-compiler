-- Firmiana (fix/elm-strict): a `.elm` module that uses Firmiana syntax gets Elm's own syntax error (the parser's Elm mode,
-- Parse.ElmStrict) and one hint line more.
module Reporting.ElmStrictHint
  ( withHint
  , hintText
  )
  where


import qualified Reporting.Doc as D
import qualified Reporting.Report as Report


hintText :: String
hintText =
  "This is Firmiana syntax; rename the file to .fmn"


withHint :: Report.Report -> Report.Report
withHint (Report.Report title region suggestions message) =
  Report.Report title region suggestions (D.stack [ message, D.toSimpleHint hintText ])
