{-# OPTIONS_GHC -Wall #-}
module DevMode
  ( chosen
  , refusal
  , notFor
  , compiler
  , hasShims
  , note
  )
  where


-- DEV-1 (docs/notes/DEV-BUILD.md): development builds. `fmn make --output=PROG` leaves out the passes that Firmiana.DevBuild names and
-- runs a fast C compiler; `--optimize` makes the production build. `--output=x.c` is production C, and with --dev the development C.
-- `fmn run` and `fmn test` build as
-- `make --output=PROG` does. --debug (-O0 -g), WebAssembly and the .gui outputs build as before.


import qualified System.Environment as Env

import qualified Firmiana.Manifest as Manifest
import qualified FfiProject
import qualified Native
import qualified Root as R


-- | is this a development build? The flags --dev, --optimize and --debug; is the output a native executable?
chosen :: Bool -> Bool -> Bool -> Bool -> Bool
chosen dev optimize debug executable =
  dev || (executable && not optimize && not debug)


-- | --dev beside a flag that asks for another build
refusal :: Bool -> Bool -> Bool -> Maybe String
refusal dev optimize debug
  | dev && optimize = Just (both "--optimize" "the production build: slower to make, faster to run")
  | dev && debug = Just (both "--debug" "an executable for a debugger (-O0 -g)")
  | otherwise = Nothing
  where
    both flag what =
      "@@ TWO KINDS OF BUILD\n"
      ++ "--dev asks for a development build and " ++ flag ++ " for " ++ what ++ ". Give only one of them."


-- | --dev with an output that has no development build
notFor :: String
notFor =
  "@@ NO DEVELOPMENT BUILD\n"
  ++ "--dev is for native programs: an executable (--output=NAME, where it is the default) or C (--output=x.c). WebAssembly,\n"
  ++ "JavaScript and .gui outputs have no development build. Remove --dev."


-- | the C compiler of a development build, as the value of --cc: --cc itself; $CC (Nothing: Native.resolve reads it); else tcc, clang
-- or gcc, the first one found; else Nothing (cc). `threads`: the program reaches Concurrent.spawn. tcc has no thread local storage and
-- would run its processes on one thread, so tcc comes last. `shims`: the project has C of its own, which may need more than tcc takes
compiler :: Maybe String -> Bool -> Bool -> IO (Maybe String)
compiler flag threads shims =
  do  cc <- Env.lookupEnv "CC"
      case (flag, fmap words cc) of
        (Just _, _) -> return flag
        (_, Just (_ : _)) -> return Nothing
        _ | threads || shims -> firstOf ["clang", "gcc", "cc", "tcc"]
          | otherwise -> firstOf ["tcc", "clang", "gcc"]
  where
    firstOf names =
      case names of
        [] -> return Nothing
        name : more -> Native.findProg name >>= maybe (firstOf more) (\_ -> return (Just name))


-- | does the project list C sources ("firmiana"."c-ffi")? Settings that cannot be read are reported by NativeFfi
hasShims :: R.Root -> IO Bool
hasShims own =
  FfiProject.inProject own $ \root ->
  do  settings <- Manifest.readCFfi root
      return (case settings of { Right (Just _) -> True; _ -> False })


note :: String
note =
  "Development build: fast to make, slower to run. Use --optimize for the production build."

