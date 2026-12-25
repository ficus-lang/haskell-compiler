-- Ficus (fix/elm-strict): a `.elm` module of a project follows Elm 0.19.3 in what it accepts and rejects, on every backend.
--
-- Syntax: it is parsed in the Elm mode (Parse.ElmStrict), so Ficus syntax gets Elm's own error; when the same source parses
-- in the Ficus mode, the error gets one hint line (Reporting.ElmStrictHint): rename the file to .fic.
--
-- Modules: the modules that Ficus adds (the overlay directory: Vector, Float32, Int8..Int64, Word8..Word64, Bitwise64,
-- Concurrent, FicOverlay*) are not importable from it: Elm's MODULE NOT FOUND, with the suggestions Elm would give (the
-- overlay modules are left out of them). The project's own modules, `.fic` ones included, stay importable; an overlay module
-- and a `.fic` module are unchanged.
module Ficus.ElmStrict
  ( isElmModule
  , parse
  , overlayImports
  , overlayNames
  )
  where


import Control.Monad (filterM)
import qualified Data.ByteString as B
import qualified Ficus.Timings as Timings
import qualified Data.List as List

import qualified AST.Prim.Module as Module
import qualified AST.Source as Src
import qualified Parse.Module as Parse
import qualified Reporting.Error.Import as Import
import qualified Reporting.Error.Syntax as Syntax



-- | a module that follows Elm 0.19.3: a `.elm` file that is not a module of the overlay (`ficCode`: Build.isFicCode)
isElmModule :: Bool -> Bool
isElmModule ficCode =
  not ficCode


-- | parse a module; `fic` gives `extern` (a .fic file), `elm` the Elm mode (isElmModule)
parse :: Bool -> Bool -> Parse.ProjectType -> B.ByteString -> IO (Either Syntax.Error Src.Module)
parse fic elm projectType source =
  do  result <- Timings.timedIO "module: parse" (\_ -> Parse.fromByteStringMode fic elm projectType source)
      case result of
        Left err | elm ->
          -- FFI-e1: the Ficus parse has `extern` too, so an `extern` or `extern task` declaration in a .elm file gets the hint
          do  ficus <- Parse.fromByteStringMode True False projectType source
              return $ Left $
                case ficus of
                  Right _ -> Syntax.ElmStrictSyntax err
                  Left _  -> err
        _ ->
          return result


-- | the imports of an Elm module that only a module of the overlay answers (`onlyOverlay`), in the order of the imports
overlayImports :: (Module.Name -> IO Bool) -> Bool -> [Src.Import] -> IO [(Module.Name, Import.Problem)]
overlayImports onlyOverlay elm imports =
  if not elm then return [] else
  do  hidden <- filterM onlyOverlay (List.nub (map Src.getImportName imports))
      return [ (n, Import.NotFound) | n <- hidden ]


-- | the names among `known` that only the overlay answers: left out of the suggestions of the report, as Elm does not know them
overlayNames :: (Module.Name -> IO Bool) -> [Module.Name] -> IO [Module.Name]
overlayNames onlyOverlay known =
  filterM onlyOverlay (List.nub known)
