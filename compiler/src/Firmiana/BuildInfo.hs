{-# LANGUAGE TemplateHaskell #-}
-- | DIST-1: the git commit and date of the source, fixed when this module is compiled (touch the file to refresh them).
-- FIRMIANA_BUILD_COMMIT and FIRMIANA_BUILD_DATE override git (a tarball built outside a checkout).
module Firmiana.BuildInfo (buildCommit, buildDate) where

import Firmiana.BuildGit (fixed)


buildCommit :: String
buildCommit =
  $(fixed "FIRMIANA_BUILD_COMMIT" ["rev-parse", "--short=8", "HEAD"] True)


buildDate :: String
buildDate =
  $(fixed "FIRMIANA_BUILD_DATE" ["log", "-1", "--format=%cs"] False)
