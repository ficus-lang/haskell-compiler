module FfiProject
  ( building
  , inProject
  )
  where

-- FFI-test: `ficus test` builds a project of its own under elm-stuff/ficus-test, but the "c-ffi" settings are those of the
-- project under test, and their paths are relative to it. `ficus test` names that folder in $FICUS_TEST_CFFI for the build
-- of the test program; that `make` then reads the settings there (NativeFfi) and runs the C compiler in that folder, so
-- relative paths in "cflags" and "ldflags" mean what they mean to `make` in the project. Nothing changes without "c-ffi".

import qualified System.Directory as Dir
import qualified System.Environment as Env

import qualified Ficus.Manifest as Manifest
import qualified Root as R


variable :: String
variable =
  "FICUS_TEST_CFFI"


-- | runs `action`, a build of the generated project of the project `root` in the folder `rootDir`
building :: R.Root -> FilePath -> IO a -> IO a
building root rootDir action =
  do  settings <- Manifest.readCFfi root
      case settings of
        Right (Just _) ->
          do  Env.setEnv variable rootDir
              result <- action
              Env.setEnv variable ""     -- the test program does not get it
              return result

        _ ->
          action


-- | in a build of `ficus test`, `action` with the tested project as root and current folder; else with `root`, where we are
inProject :: R.Root -> (R.Root -> IO a) -> IO a
inProject root action =
  do  named <- Env.lookupEnv variable
      case named of
        Just dir@(_ : _) -> Dir.withCurrentDirectory dir (R.pwd >>= action)
        _ -> action root
