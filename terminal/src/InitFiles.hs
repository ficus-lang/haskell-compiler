{-# LANGUAGE OverloadedStrings #-}
module InitFiles
  ( Flags(..)
  , defaults
  , outline
  , writeStarter
  )
  where

-- DX0: what `fmn init` writes besides elm.json. The compiler reads only elm.json today (firmiana.json comes with the git package
-- work), so an application gets Elm's elm.json plus src/Main.fmn (a Browser.sandbox counter) and a .gitignore; a package
-- (`--package`) gets the package elm.json with elm/core only, as in Elm's upstream `elm init --package`, and an empty src/.

import qualified Data.Map as Map
import qualified Data.NonEmptyList as NE
import qualified System.Directory as Dir
import qualified System.FilePath as FP

import qualified Elm.Constraint as Con
import qualified Elm.Licenses as Licenses
import qualified Elm.Outline as Outline
import qualified Elm.Package as Pkg
import qualified Elm.Version as V
import qualified Root as R


newtype Flags =
  Flags
    { _package :: Bool
    }


-- | the packages to solve for
defaults :: Flags -> Map.Map Pkg.Name Con.Constraint
defaults (Flags package) =
  if package
    then Map.fromList [ (Pkg.core, Con.anything) ]
    else Map.fromList [ (Pkg.core, Con.anything), (Pkg.browser, Con.anything), (Pkg.html, Con.anything) ]


-- | the outline, given the solved versions of the defaults (directs) and of the rest (indirects)
outline :: Flags -> Map.Map Pkg.Name V.Version -> Map.Map Pkg.Name V.Version -> Outline.Outline
outline (Flags package) directs indirects =
  if package
    then Outline.Pkg $
           Outline.PkgOutline Pkg.dummyName Outline.defaultSummary Licenses.bsd3 V.one (Outline.ExposedList [])
             (Map.map Con.untilNextMajor directs) Map.empty Con.defaultElm
    else Outline.App $
           Outline.AppOutline V.compiler (NE.List (R.Relative "src") []) directs indirects Map.empty Map.empty


-- | src/Main.fmn and .gitignore of an application; a file that is already there is left alone
writeStarter :: Flags -> FilePath -> IO [FilePath]
writeStarter (Flags package) root =
  if package
    then return []
    else
      do  main <- writeNew (root FP.</> "src" FP.</> "Main.fmn") mainFmn
                    [root FP.</> "src" FP.</> "Main.elm"]
          ignore <- writeNew (root FP.</> ".gitignore") "elm-stuff\n" []
          return (main ++ ignore)


writeNew :: FilePath -> String -> [FilePath] -> IO [FilePath]
writeNew file text others =
  do  taken <- or <$> mapM Dir.doesFileExist (file : others)
      if taken
        then return []
        else writeFile file text >> return [FP.makeRelative "." file]


mainFmn :: String
mainFmn =
  unlines
    [ "module Main exposing (main)"
    , ""
    , "import Browser"
    , "import Html exposing (Html, button, div, text)"
    , "import Html.Events exposing (onClick)"
    , ""
    , ""
    , "type Msg"
    , "    = Increment"
    , "    | Decrement"
    , ""
    , ""
    , "main : Program () Int Msg"
    , "main ="
    , "    Browser.sandbox { init = 0, update = update, view = view }"
    , ""
    , ""
    , "update : Msg -> Int -> Int"
    , "update msg count ="
    , "    case msg of"
    , "        Increment ->"
    , "            count + 1"
    , ""
    , "        Decrement ->"
    , "            count - 1"
    , ""
    , ""
    , "view : Int -> Html Msg"
    , "view count ="
    , "    div []"
    , "        [ button [ onClick Decrement ] [ text \"-\" ]"
    , "        , div [] [ text (String.fromInt count) ]"
    , "        , button [ onClick Increment ] [ text \"+\" ]"
    , "        ]"
    ]
