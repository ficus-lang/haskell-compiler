{-# OPTIONS_GHC -Wall #-}
{-# LANGUAGE OverloadedStrings #-}
-- Ficcus (ITER-d, docs/ITER-DESIGN.md section 7.5): the AMBIGUOUS TYPE text of `toIter` / `fromIter` when no use settles the
-- container (`fromIter` with an undetermined result is an error, never a default).
module Reporting.Error.Iter
  ( ambiguous
  , builtinNote
  )
  where


import Data.List (intercalate)

import qualified AST.IterMembers as IterMembers
import qualified AST.Members as Members
import qualified AST.Prim.Name as N
import qualified Reporting.Doc as D
import qualified Type.Error as ET


-- | the headline and the advice; `Nothing` when the needed members are not those of `Iter` (their types name no `Iter`)
ambiguous :: [(N.Name, ET.Type)] -> [String] -> Maybe N.Name -> Maybe (String, [D.Doc])
ambiguous needed owners valueName =
  case [ N.toChars m | (m, t) <- needed, IterMembers.isMember (N.toChars m), mentionsIter t ] of
    [] -> Nothing
    member : _ ->
      let
        building = member == "fromIter"
        types = IterMembers.containerNames ++ [ o | o <- owners, o `notElem` IterMembers.containerNames ]
        example =
          case valueName of
            Just name -> N.toChars name ++ " = List." ++ member ++ " ..."
            Nothing -> "List." ++ member
      in
      Just
        ( if building
            then "I cannot tell which container `fromIter` should build here:"
            else "I cannot tell which container `toIter` should read here:"
        , [ D.reflow $
              "Nothing around it settles the type. " ++ listOf types ++ " have `" ++ member ++ "`."
          , D.reflow $
              (if building then "Add a type annotation for the result" else "Add a type annotation for the argument")
              ++ ", or name the container in the call, for example:"
          , D.indent 4 (D.dullyellow (D.fromChars example))
          ]
        )
  where
    listOf names =
      case map (\n -> "`" ++ n ++ "`") names of
        [one] -> one
        quoted -> intercalate ", " (init quoted) ++ " and " ++ last quoted

    mentionsIter tipe =
      case tipe of
        ET.Lambda a b rest -> any mentionsIter (a : b : rest)
        ET.Type home name args -> IterMembers.isIterTypeId (Members.typeId home name) || any mentionsIter args
        ET.Alias _ _ _ real -> mentionsIter real
        _ -> False


-- | the sentence added to the note about the built-in types when `toIter` or `fromIter` is what a type lacks
builtinNote :: [(N.Name, ET.Type)] -> [String]
builtinNote needed =
  [ "`toIter` and `fromIter` are attached functions of `List`, `Array`, `Vector`, `Set` and `Dict`, and of a custom type\
    \ that defines them."
  | any (IterMembers.isMember . N.toChars . fst) needed
  ]
