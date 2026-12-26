module Lsp.Buffer
  ( annotated
  )
  where

-- L5 (docs/notes/L5.md): what the open buffer's parse says before any save: the values that have a type annotation there, so that
-- their "no type annotation" hints go as soon as the annotation is typed. A buffer that does not parse is recovered as L4 does
-- (Parse.Recover); one that does not recover gives Nothing (the last answer stays).

import qualified AST.Source as Src
import qualified Data.ByteString.UTF8 as BU
import qualified AST.Prim.Name as N
import qualified Firmiana.ElmStrict as ElmStrict
import qualified Lsp.Index as Index
import qualified Parse.Module as Parse
import qualified Parse.Recover as Recover
import qualified Reporting.Annotation as A


-- | the names (of a `where` member: its own name) and rows (from 1) of the values with an annotation
annotated :: Bool -> [Char] -> IO (Maybe [([Char], Int)])
annotated fmn source =
  do  let parse = ElmStrict.parse fmn (ElmStrict.isElmModule fmn) Parse.Application
      result <- parse (BU.fromString source)
      case result of
        Right modul ->
          return (Just (typed modul))

        Left _ ->
          do  salvaged <- Recover.salvage parse source
              case salvaged of
                Just (_, Just (_, modul)) -> return (Just (typed modul))
                _ -> return Nothing


typed :: Src.Module -> [([Char], Int)]
typed (Src.Module _ _ _ _ values _ _ _ _) =
  [ (ownName (N.toChars name), rowOf region) | A.At _ (Src.Value (A.At region name) _ _ (Just _)) <- values ]


rowOf :: A.Region -> Int
rowOf region =
  case Index.rangeOf region of
    Index.Range row _ _ _ -> row


-- | `Type$$member` (Parse.Members) is `member`
ownName :: [Char] -> [Char]
ownName name =
  reverse (takeWhile (/= '$') (reverse name))
