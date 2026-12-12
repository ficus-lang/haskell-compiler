{-# OPTIONS_GHC -Wall #-}
{-# LANGUAGE OverloadedStrings #-}
-- Ficcus (RANGE-2, docs/ITER-DESIGN.md section 6): the text for a chain of `..` with more than three parts.
module Reporting.Error.Range
  ( tooManyParts
  )
  where


import qualified Reporting.Annotation as A
import qualified Reporting.Doc as D
import qualified Reporting.Render.Code as Code
import qualified Reporting.Report as Report


tooManyParts :: Code.Source -> A.Region -> Int -> Report.Report
tooManyParts source region count =
  Report.Report "TOO MANY PARTS IN A RANGE" region [] $
    Code.toSnippet source region Nothing
      ( D.reflow $
          "This range has " ++ show count ++ " parts, but a range has two or three:"
      , D.stack
          [ D.indent 4 $ D.vcat
              [ D.dullyellow "first .. last" <> "            -- 1 .. 5 is 1, 2, 3, 4, 5"
              , D.dullyellow "first .. step .. last" <> "    -- 0 .. 5 .. 20 is 0, 5, 10, 15, 20"
              ]
          , D.reflow
              "The step is the difference from one element to the next; a negative step counts down."
          , D.toSimpleNote
              "To use a range as a part of something else, put it in parentheses: Iter.zip (1 .. 3) (7 .. 9)"
          ]
      )
