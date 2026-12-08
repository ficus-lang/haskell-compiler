{-# OPTIONS_GHC -Wall #-}
-- Ficcus (ITER-a): the import behind `a .. b`. A `.fic` module whose expressions use the operator (Parse.RangeSugar) gets
-- `import Iter as FicRange`, so the build crawls `Iter` and Canonicalize.RangeSugar can name `Iter.range` without an import
-- of the program. The zero region marks it: no import of a source has it.
module Parse.RangeImport
  ( add
  , prefix
  )
  where


import qualified AST.Prim.Module as Module
import qualified AST.Source as Src
import qualified Reporting.Annotation as A
import qualified String as S


iterModule :: Module.Name
iterModule =
  Module.fromString (S.fromChars "Iter")


prefix :: Module.Prefix
prefix =
  Module.toPrefix (Module.fromString (S.fromChars "FicRange"))


add :: Src.Module -> Src.Module
add modul@(Src.Module name exports docs imports values unions aliases binops effects) =
  case name of
    Just (A.At _ n) | n == iterModule -> modul      -- `Iter` itself cannot use the operator
    _ ->
      Src.Module name exports docs (imports ++ [ range ]) values unions aliases binops effects
  where
    range = Src.Import (A.At A.zero iterModule) (Just prefix) (Src.Explicit [])
