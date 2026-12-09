{-# OPTIONS_GHC -Wall #-}
{-# LANGUAGE TemplateHaskell #-}
-- | Ficcus ITER-a (docs/ITER-DESIGN.md): the core modules `Step` (overlay/Step.elm) and `Iter` (overlay/Iter.fic), written into
-- the overlay directory of a build to C or to JavaScript. Neither has kernels. The conversions from and to `Vector` of `Iter`
-- stand between the lines `--{VECTOR` and `--}VECTOR`: they are left out when a module `Vector` of the project or of a package
-- wins over the overlay's (it need not have the functions they use).
module Ficus.IterOverlay
  ( stepSource, stepFileName
  , iterSource, iterFileName
  , iterNoVectorSource, iterNoVectorFileName
  , llistSource, llistFileName
  )
  where


import qualified Data.List as List

import Ficus.Mono.Embed (embedFiles)


stepSource :: String
stepSource =
  $(embedFiles [ "overlay/Step.elm" ])


stepFileName :: FilePath
stepFileName = "Step.elm"


iterSource :: String
iterSource =
  $(embedFiles [ "overlay/Iter.fic" ])


iterFileName :: FilePath
iterFileName = "Iter.fic"


-- | ITER-f: the bridge between `Iter` and `Lazy` (overlay/LList.fic); it imports both, so it is written where they are
llistSource :: String
llistSource =
  $(embedFiles [ "overlay/LList.fic" ])


llistFileName :: FilePath
llistFileName = "LList.fic"


-- | kept beside `Iter.fic`; Build reads it instead when a package exposes a module `Vector`
iterNoVectorFileName :: FilePath
iterNoVectorFileName = "Iter.novector.txt"


iterNoVectorSource :: String
iterNoVectorSource =
  unlines (outside (lines iterSource))
  where
    outside ls =
      case break (marked "--{VECTOR") ls of
        (before, []) -> before
        (before, _ : inner) -> before ++ outside (drop 1 (dropWhile (not . marked "--}VECTOR") inner))
    marked m l = m `List.isPrefixOf` dropWhile (== ' ') l
