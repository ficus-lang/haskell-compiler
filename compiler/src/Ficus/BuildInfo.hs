{-# LANGUAGE TemplateHaskell #-}
-- | DIST-1: the git commit and date of the source, fixed when this module is compiled (touch the file to refresh them).
-- FICUS_BUILD_COMMIT and FICUS_BUILD_DATE override git (a tarball built outside a checkout).
module Ficus.BuildInfo (buildCommit, buildDate) where

import Ficus.BuildGit (fixed)


buildCommit :: String
buildCommit =
  $(fixed "FICUS_BUILD_COMMIT" ["rev-parse", "--short=8", "HEAD"] True)


buildDate :: String
buildDate =
  $(fixed "FICUS_BUILD_DATE" ["log", "-1", "--format=%cs"] False)
