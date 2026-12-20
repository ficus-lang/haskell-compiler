{-# LANGUAGE OverloadedStrings #-}
module Playground.Work
  ( run
  )
  where

-- PG-5 (docs/notes/PG-5.md): the work that `ficus playground` does in a child besides compiling (`__playground-compile MB` and then
-- one of these): add a package (`ficus install`'s own code, its question answered with yes), remove one (Uninstall), fetch the
-- package list.

import qualified Data.ByteString as BS
import qualified Data.ByteString.UTF8 as BU
import qualified System.Exit as Exit
import qualified System.IO as IO

import qualified Elm.Package as Pkg
import qualified Http
import qualified Install
import qualified Parse.Primitives as P
import qualified Playground.Packages as Packages
import qualified Uninstall


-- | Nothing: these arguments are a command of the program, for the caller to run.
run :: [String] -> Maybe (IO ())
run args =
  case args of
    [ "__add", name ] ->
      Just (withPackage name (\pkg -> Install.run (Install.InstallYes pkg) ()))

    [ "__remove", name ] ->
      Just (withPackage name Uninstall.run)

    [ "__index", url, path ] ->
      Just (fetchIndex url path)

    _ ->
      Nothing


failWith :: String -> IO ()
failWith message =
  do  IO.hPutStrLn IO.stderr message
      Exit.exitWith (Exit.ExitFailure 1)


withPackage :: String -> (Pkg.Name -> IO ()) -> IO ()
withPackage name use =
  do  parsed <- P.fromByteString (P.specialize (\_ _ -> ()) Pkg.parser) (\_ -> ()) (BU.fromString name)
      case parsed of
        Left () -> failWith ("Not a package name: " ++ name)
        Right pkg -> use pkg


-- | The package list at the URL, checked and written to the file (the file is kept when it is no list).
fetchIndex :: String -> FilePath -> IO ()
fetchIndex url path =
  do  manager <- Http.getManager
      result <- Http.get manager url [] (\_ -> ()) (\body -> return (Right body))
      case result of
        Left () ->
          failWith ("I could not fetch the package list from " ++ url ++ ": is there a network connection?")

        Right body ->
          do  isList <- Packages.isCatalog body
              if isList
                then BS.writeFile path body
                else failWith ("What " ++ url ++ " answered is not a package list.")
