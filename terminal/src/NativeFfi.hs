module NativeFfi
  ( Link(..)
  , noLink
  , prepare
  , ffiJsonPath
  )
  where

-- FFI-a2 (FFI-D8): the C of a project's "firmiana"."c-ffi" settings (Firmiana.Manifest), for the C outputs of `make`
-- (`--output=x.c`, `--output=NAME`) and `run`.
--
-- * `<c>.ffi.json` beside the generated C (x.c -> x.ffi.json; NAME -> elm-stuff/firmiana-native/NAME.ffi.json) records the
--   sources with their SHA-256, the settings, and what pkg-config gave (flags and version). A program whose manifest has
--   no "c-ffi" writes no such file, and its C and its link are exactly as before.
-- * For an executable each source (shim) is compiled on its own (`cc -c`) with its own flags: -O2 (or -O0 -g with
--   --debug), the include dirs, pkg-config's --cflags, "cflags", and last <bin>/../share/firmiana/include (FfiInclude: the
--   header fmn_ffi.h of a released fmn). The generated C keeps the fixed recipe of
--   Native.ccFlags. The link adds the objects, "ldflags", pkg-config's --libs and -l of "libraries", before -lm.
-- * FFI-CHECK: each source is compiled with the prototypes that the externs of the program need (ShimCheck).
-- * The shims use the same C compiler as the generated C (--cc, $CC, cc): tcc 0.9.28 cannot link objects made by gcc
--   (".note.GNU-stack" section type conflict), so one compiler for every unit is the default that works everywhere.

import qualified Control.Exception as E
import qualified Data.ByteString.Builder as B
import qualified Data.ByteString.Lazy as BL
import qualified Data.Digest.Pure.SHA as SHA
import qualified Data.List as List
import qualified System.Directory as Dir
import qualified System.Exit as Exit
import qualified System.FilePath as FP
import qualified System.Process as Proc

import qualified CcFlags

import qualified Firmiana.Manifest as Manifest
import qualified FfiInclude
import qualified FfiProject
import qualified ShimCheck
import qualified Json.Encode as JE
import Json.Encode ((==>))
import qualified Root as R


-- | what the link of the executable adds: the shim objects, then the link flags
data Link =
  Link
    { _objects :: [FilePath]
    , _linkFlags :: [String]
    }


noLink :: Link
noLink =
  Link [] []


-- | x.c -> x.ffi.json
ffiJsonPath :: FilePath -> FilePath
ffiJsonPath cFile =
  FP.replaceExtension cFile "ffi.json"


data PkgConf =
  PkgConf
    { _pcName :: String
    , _pcVersion :: String
    , _pcCflags :: [String]
    , _pcLibs :: [String]
    }


-- | read the settings, write `<c>.ffi.json` and, for an executable (`Just compile`), compile the shims. Left = a report in
-- the "@@ TITLE" form of Exit.MakeFirmiana. `compile` runs the C compiler with the given arguments (Native.compileUnit).
-- `locate`: the checks of the externs, for the project whose settings these are (ShimCheck.locate)
prepare :: R.Root -> FilePath -> Maybe (Maybe FilePath -> [String] -> IO (Either String ())) -> Bool -> (R.Root -> IO ShimCheck.Checks) -> IO (Either String Link)
prepare own cFile maybeCompile debug locate =
  FfiProject.inProject own $ \root ->     -- FFI-test: `fmn test` takes the settings of the project under test
  do  settings <- Manifest.readCFfi root
      case settings of
        Left _ ->
          return (Left ("@@ BAD FIRMIANA SETTINGS\nI cannot read the \"firmiana\" object of " ++ R.manifestName root ++ "."))

        Right Nothing ->
          return (Right noLink)

        Right (Just cffi) ->
          do  let absP p = R.toAbsolutePath root (R.Relative p)
              missing <- filterM' (fmap not . Dir.doesFileExist . absP) (Manifest._sources cffi)
              case missing of
                m : _ ->
                  return $ Left $
                    "@@ MISSING C SOURCE\n"
                    ++ "The \"c-ffi\" settings of " ++ R.manifestName root ++ " list the C source\n"
                    ++ "\n    " ++ m ++ "\n\n"
                    ++ "but I cannot find it (paths are relative to the project directory). Is there a typo?"
                [] ->
                  do  confs <- traverse pkgConfig (Manifest._pkgConfig cffi)
                      case sequence confs of
                        Left problem -> return (Left problem)
                        Right pcs ->
                          do  hashes <- traverse (\s -> SHA.showDigest . SHA.sha256 <$> BL.readFile (absP s)) (Manifest._sources cffi)
                              writeFfiJson (ffiJsonPath cFile) cffi (zip (Manifest._sources cffi) hashes) pcs
                              case maybeCompile of
                                Nothing -> return (Right noLink)
                                Just compile -> locate root >>= compileShims root cFile compile debug cffi pcs


compileShims :: R.Root -> FilePath -> (Maybe FilePath -> [String] -> IO (Either String ())) -> Bool -> Manifest.CFfi -> [PkgConf] -> ShimCheck.Checks -> IO (Either String Link)
compileShims root cFile compile debug cffi pcs checks =
  do  kit <- FfiInclude.kitFlags
      let absP p = R.toAbsolutePath root (R.Relative p)
          objDir = FP.dropExtension cFile ++ "-ffi"
          theirFlags = concatMap _pcCflags pcs ++ Manifest._cflags cffi
          shimFlags =
            (if debug then ["-O0", "-g"] else CcFlags.optimized)
            ++ map (("-I" ++) . absP) (Manifest._includeDirs cffi)
            ++ theirFlags
            ++ kit
          objFor (k, src) = objDir FP.</> (show (k :: Int) ++ "-" ++ FP.takeBaseName src ++ ".o")
          units = zip [1 ..] (Manifest._sources cffi)
      Dir.createDirectoryIfMissing True objDir
      ShimCheck.write objDir checks
      results <- traverse (\u@(_, src) -> ShimCheck.compile compile shimFlags checks (src, absP src) (objFor u)) units
      case sequence results of
        Left problem ->
          do  let failed = [ absP src | ((_, src), Left _) <- zip units results ]
              note <- FfiInclude.missingNote failed (map absP (Manifest._includeDirs cffi)) theirFlags
              return (Left (problem ++ note))
        Right _ ->
          return $ Right $ Link (map objFor units) $
              Manifest._ldflags cffi
              ++ concatMap _pcLibs pcs
              ++ map ("-l" ++) (Manifest._libraries cffi)


filterM' :: (a -> IO Bool) -> [a] -> IO [a]
filterM' p xs =
  map fst . filter snd . zip xs <$> traverse p xs


pkgConfig :: String -> IO (Either String PkgConf)
pkgConfig name =
  do  cflags <- query ["--cflags", name]
      libs <- query ["--libs", name]
      version <- query ["--modversion", name]
      return $
        case (cflags, libs, version) of
          (Right c, Right l, Right v) -> Right (PkgConf name (unwords (words v)) (words c) (words l))
          _ ->
            Left $
              "@@ PKG-CONFIG FAILED\n"
              ++ "The \"c-ffi\" settings list the pkg-config package " ++ name ++ ", but\n"
              ++ "\n    pkg-config --cflags --libs " ++ name ++ "\n\n"
              ++ "failed" ++ either (\e -> ":\n\n" ++ e) (const ".") (cflags >> libs >> version)
              ++ "\nIs the library (and its development files) installed, and is PKG_CONFIG_PATH right?"
  where
    query args =
      do  result <- E.try (Proc.readProcessWithExitCode "pkg-config" args "")
          return $
            case result of
              Left e -> let _ = e :: E.IOException in Left "    pkg-config is not installed"
              Right (Exit.ExitSuccess, out, _) -> Right out
              Right (_, _, err) -> Left (List.intercalate "\n" (map ("    " ++) (lines err)))


writeFfiJson :: FilePath -> Manifest.CFfi -> [(String, String)] -> [PkgConf] -> IO ()
writeFfiJson path cffi hashes pcs =
  do  Dir.createDirectoryIfMissing True (FP.takeDirectory path)
      BL.writeFile path $ B.toLazyByteString $ JE.encode value <> B.char7 '\n'
  where
    strs = JE.list JE.chars
    value =
      JE.object
        [ "sources" ==> JE.list (\(s, h) -> JE.object [ "path" ==> JE.chars s, "sha256" ==> JE.chars h ]) hashes
        , "include-dirs" ==> strs (Manifest._includeDirs cffi)
        , "pkg-config" ==>
            JE.list
              (\pc -> JE.object
                [ "name" ==> JE.chars (_pcName pc)
                , "version" ==> JE.chars (_pcVersion pc)
                , "cflags" ==> strs (_pcCflags pc)
                , "libs" ==> strs (_pcLibs pc)
                ])
              pcs
        , "libraries" ==> strs (Manifest._libraries cffi)
        , "cflags" ==> strs (Manifest._cflags cffi)
        , "ldflags" ==> strs (Manifest._ldflags cffi)
        ]

