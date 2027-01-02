-- | DIST-1: the names a distributed `fmn` shows and the places it looks for its support files.
module Firmiana.Dist
  ( firmianaVersion
  , versionText
  , firmianaVersionText
  , exeName
  , defaultHomeName
  , wasiSdkCandidates
  , explicitWasiSdk
  , noSdkNotice
  , browserRunRefusal
  , explainHomeError
  ) where

import qualified Data.List as List
import qualified System.Environment as Env
import qualified System.FilePath as FP

import qualified Firmiana.BuildInfo as B


firmianaVersion :: String
firmianaVersion = "0.1.0-beta"


-- | `fmn --version`: exactly what Elm 0.19.3 prints, whatever the binary is called (tools parse it)
versionText :: String
versionText = "0.19.3"


-- | `fmn version` and the head of `fmn --help`
firmianaVersionText :: String
firmianaVersionText =
  "fmn " ++ firmianaVersion ++ " (" ++ B.buildCommit ++ ", " ++ B.buildDate ++ ")\nbased on Elm 0.19.3"


-- | the name help and usage texts use, whatever the file is called
exeName :: String
exeName = "fmn"


-- | the default package home, below the user's home directory (Elm's ~/.elm is never used)
defaultHomeName :: String
defaultHomeName = ".firmiana"


-- | where wasi-sdk is looked up, in this order: (what it is, directory)
wasiSdkCandidates :: IO [(String, FilePath)]
wasiSdkCandidates =
  do  env <- explicitWasiSdk
      exe <- Env.getExecutablePath
      let beside = FP.takeDirectory (FP.takeDirectory exe) FP.</> "share" FP.</> "firmiana" FP.</> "wasi-sdk"
      -- an explicit WASI_SDK_PATH is the only candidate: a wrong path is reported, never silently replaced by another SDK
      return $
        case env of
          Just d -> [ ("$WASI_SDK_PATH", d) ]
          Nothing -> [ ("<bin>/../share/firmiana/wasi-sdk", beside), ("/opt/wasi-sdk", "/opt/wasi-sdk") ]


-- | WASI_SDK_PATH when it is set and not empty
explicitWasiSdk :: IO (Maybe FilePath)
explicitWasiSdk =
  do  env <- Env.lookupEnv "WASI_SDK_PATH"
      return (case env of { Just d | not (null d) -> Just d; _ -> Nothing })


-- | DIST-3: the notice of a JavaScript index.html made for want of a wasi-sdk; the argument is explicitWasiSdk
noSdkNotice :: Maybe FilePath -> String
noSdkNotice explicit =
  "Notice: " ++ what ++ ", so index.html is JavaScript; it would be WebAssembly with one."
  where
    what =
      case explicit of
        Just d -> "no usable wasi-sdk at WASI_SDK_PATH (" ++ d ++ ")"
        Nothing -> "no wasi-sdk found (set WASI_SDK_PATH)"


-- | DIST-3: `fmn run` of a browser program would run a page without a page and print nothing. Given the entry file and
-- the generated C: the refusal when main is a browser program (its C starts the browser runtime, Firmiana.Mono.CGen.Entry).
-- A static view (main : Html msg) prints its HTML and is not refused.
browserRunRefusal :: FilePath -> String -> Maybe String
browserRunRefusal entry cText
  | "fmn_browser_start();                     /* DOM-b" `List.isInfixOf` cText =
      Just ( "@@ BROWSER PROGRAM\n"
             ++ "main is a browser program, which runs in a page, not from a command line. Build the page and open\n"
             ++ "index.html in a browser:\n"
             ++ "\n"
             ++ "    fmn make " ++ entry )
  | otherwise = Nothing


explainHomeError :: FilePath -> String -> String
explainHomeError dir why =
  "I cannot use " ++ dir ++ " as the Firmiana package home: " ++ why ++ "\n"
    ++ "Set FIRMIANA_HOME (or ELM_HOME) to a directory you can write, or make " ++ dir ++ " writable.\n"
    ++ "The default is ~/.firmiana; Elm's ~/.elm is never written to."
