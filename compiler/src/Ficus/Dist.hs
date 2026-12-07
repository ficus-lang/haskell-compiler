-- | DIST-1: the names a distributed `ficus` shows and the places it looks for its support files.
module Ficus.Dist
  ( ficusVersion
  , versionText
  , ficusVersionText
  , exeName
  , defaultHomeName
  , wasiSdkCandidates
  , explainHomeError
  ) where

import qualified System.Environment as Env
import qualified System.FilePath as FP

import qualified Ficus.BuildInfo as B


ficusVersion :: String
ficusVersion = "0.1.0-dev"


-- | `ficus --version`: exactly what Elm 0.19.3 prints, whatever the binary is called (tools parse it)
versionText :: String
versionText = "0.19.3"


-- | `ficus version` and the head of `ficus --help`
ficusVersionText :: String
ficusVersionText =
  "ficus " ++ ficusVersion ++ " (" ++ B.buildCommit ++ ", " ++ B.buildDate ++ ")\nbased on Elm 0.19.3"


-- | the name help and usage texts use, whatever the file is called
exeName :: String
exeName = "ficus"


-- | the default package home, below the user's home directory (Elm's ~/.elm is never used)
defaultHomeName :: String
defaultHomeName = ".ficus"


-- | where wasi-sdk is looked up, in this order: (what it is, directory)
wasiSdkCandidates :: IO [(String, FilePath)]
wasiSdkCandidates =
  do  env <- Env.lookupEnv "WASI_SDK_PATH"
      exe <- Env.getExecutablePath
      let beside = FP.takeDirectory (FP.takeDirectory exe) FP.</> "share" FP.</> "ficus" FP.</> "wasi-sdk"
      -- an explicit WASI_SDK_PATH is the only candidate: a wrong path is reported, never silently replaced by another SDK
      return $
        case env of
          Just d | not (null d) -> [ ("$WASI_SDK_PATH", d) ]
          _ -> [ ("<bin>/../share/ficus/wasi-sdk", beside), ("/opt/wasi-sdk", "/opt/wasi-sdk") ]


explainHomeError :: FilePath -> String -> String
explainHomeError dir why =
  "I cannot use " ++ dir ++ " as the Ficus package home: " ++ why ++ "\n"
    ++ "Set FICUS_HOME (or ELM_HOME) to a directory you can write, or make " ++ dir ++ " writable.\n"
    ++ "The default is ~/.ficus; Elm's ~/.elm is never written to."
