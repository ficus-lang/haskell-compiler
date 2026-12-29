{-# LANGUAGE OverloadedStrings #-}
module Uninstall
  ( run
  )
  where

-- PG-5 (docs/notes/PG-5.md): drop a direct dependency. There is no `fmn uninstall` command; the playground's Remove runs this in
-- a child.
--
-- An application's elm.json pins every package of one solution. The new one is made as Install makes it, with the same ladder of
-- constraints: first every package at the version it has (so nothing moves), else the remaining direct dependencies exactly,
-- within the next minor, the next major, and free. Of the solution only what the remaining direct dependencies and test
-- dependencies reach is kept: direct, then indirect (reached from direct), test-direct, and test-indirect. So a package that
-- another one needs moves to "indirect", and packages that only the removed one needed go. elm/json stays in every application,
-- needed or not: Outline.read refuses one without it.

import qualified Data.Map as Map
import qualified System.Exit as Exit
import qualified System.IO as IO

import qualified Deps.Registry as Registry
import qualified Deps.Solver as Solver
import qualified Elm.Constraint as C
import qualified Elm.Details as Details
import qualified Elm.Package as Pkg
import qualified Elm.Outline as Outline
import qualified Elm.Version as V
import qualified Firmiana.GitPackages as GitPackages
import qualified Firmiana.KeepJson as KeepJson
import qualified Reporting
import qualified Reporting.Exit as Exit
import qualified Reporting.Task as Task
import qualified Root as R


type Task = Task.Task Exit.Install


run :: Pkg.Name -> IO ()
run pkg =
  do  failure <- Reporting.attempt Exit.installToReport (attempt pkg)
      case failure of
        Nothing ->
          putStrLn "Success!"

        Just message ->
          do  IO.hPutStrLn IO.stderr message
              Exit.exitWith (Exit.ExitFailure 1)


-- | Right Nothing: done. Right (Just why): refused, nothing was written.
attempt :: Pkg.Name -> IO (Either Exit.Install (Maybe String))
attempt pkg =
  do  maybeRoot <- R.findRoot
      case maybeRoot of
        Nothing ->
          return (Left Exit.InstallNoOutline)

        Just root ->
          Task.run $
            do  -- PG-6b: in a Firmiana project the packages of firmiana.lock go into the cache, as `make` does, and into the solver's registry
                stuff <- Task.io $ R.getStuff root
                Task.eio Exit.InstallGit $ GitPackages.prepare root stuff False False
                Solver.Env cache manager connection elmRegistry <- Task.eio Exit.InstallBadRegistry $ Solver.initEnv
                registry <- Task.io $ GitPackages.addLocked root elmRegistry
                let env = Solver.Env cache manager connection registry
                oldOutline <- Task.eio Exit.InstallBadOutline $ Outline.read root
                case oldOutline of
                  Outline.App outline ->
                    removeFromApp root env oldOutline pkg outline

                  Outline.Pkg outline ->
                    removeFromPkg root env oldOutline pkg outline


refusal :: Pkg.Name -> String -> String
refusal pkg why =
  "I did not remove " ++ Pkg.toChars pkg ++ ": " ++ why


-- | elm/core is in every project.
refused :: Pkg.Name -> Bool -> Maybe String
refused pkg isDirect =
  if Pkg.toChars pkg == "elm/core" then Just (refusal pkg "every project needs it.")
  else if not isDirect then Just (refusal pkg "it is not a direct dependency of this project.")
  else Nothing


removeFromPkg :: R.Root -> Solver.Env -> Outline.Outline -> Pkg.Name -> Outline.PkgOutline -> Task (Maybe String)
removeFromPkg root env oldOutline pkg outline@(Outline.PkgOutline _ _ _ _ _ deps _ _) =
  case refused pkg (Map.member pkg deps) of
    Just why ->
      return (Just why)

    Nothing ->
      do  write root env oldOutline (Outline.Pkg outline { Outline._pkg_deps = Map.delete pkg deps })
          return Nothing


removeFromApp :: R.Root -> Solver.Env -> Outline.Outline -> Pkg.Name -> Outline.AppOutline -> Task (Maybe String)
removeFromApp root env@(Solver.Env cache _ connection registry) oldOutline pkg outline@(Outline.AppOutline _ _ direct indirect testDirect testIndirect) =
  case refused pkg (Map.member pkg direct) of
    Just why ->
      return (Just why)

    Nothing ->
      let
        keptDirect = Map.delete pkg direct
        allDirects = Map.union keptDirect testDirect
        everything = Map.union (Map.union direct testDirect) (Map.union indirect testIndirect)
        ladder =
          [ Map.map C.exactly everything
          , Map.map C.exactly allDirects
          , Map.map C.untilNextMinor allDirects
          , Map.map C.untilNextMajor allDirects
          , Map.map (\_ -> C.anything) allDirects
          ]
      in
      do  result <- Task.io $ solve cache connection registry ladder
          case result of
            Solver.Ok solution ->
              let
                versions = KeepJson.solution (Map.union direct indirect) (Map.map detailsVersion solution)
                reachDirect = closure solution (Pkg.json : Map.keys keptDirect) Map.empty
                reachTest = closure solution (Map.keys testDirect) Map.empty
                newDirect = Map.intersection versions keptDirect
                newTestDirect = Map.difference (Map.intersection versions testDirect) newDirect
                newIndirect = Map.difference (Map.intersection versions reachDirect) (Map.union newDirect newTestDirect)
                newTestIndirect = Map.difference (Map.intersection versions reachTest) (Map.unions [ newDirect, newTestDirect, newIndirect ])
              in
              do  write root env oldOutline $ Outline.App $
                    outline
                      { Outline._app_deps_direct = newDirect
                      , Outline._app_deps_indirect = newIndirect
                      , Outline._app_test_direct = newTestDirect
                      , Outline._app_test_indirect = newTestIndirect
                      }
                  return Nothing

            Solver.NoSolution ->
              return (Just (refusal pkg "the other dependencies have no solution without it."))

            Solver.NoOfflineSolution ->
              return (Just (refusal pkg "without a network connection I cannot solve the other dependencies with the packages on this computer."))

            Solver.Err exit ->
              Task.throw (Exit.InstallHadSolverTrouble exit)


-- | The first of the constraint sets that has a solution.
solve :: R.PackageCache -> Solver.Connection -> Registry.Registry -> [Map.Map Pkg.Name C.Constraint] -> IO (Solver.Result (Map.Map Pkg.Name Solver.Details))
solve cache connection registry ladder =
  case ladder of
    [] ->
      return Solver.NoSolution

    constraints : others ->
      do  result <- Solver.verify cache connection registry constraints
          case result of
            Solver.Ok _ -> return result
            Solver.Err _ -> return result
            _ -> if null others then return result else solve cache connection registry others


detailsVersion :: Solver.Details -> V.Version
detailsVersion (Solver.Details version _) =
  version


-- | The packages of the solution that these need, themselves among them.
closure :: Map.Map Pkg.Name Solver.Details -> [Pkg.Name] -> Map.Map Pkg.Name () -> Map.Map Pkg.Name ()
closure solution pending visited =
  case pending of
    [] ->
      visited

    name : rest ->
      if Map.member name visited
      then closure solution rest visited
      else closure solution (needs solution name ++ rest) (Map.insert name () visited)


needs :: Map.Map Pkg.Name Solver.Details -> Pkg.Name -> [Pkg.Name]
needs solution name =
  case Map.lookup name solution of
    Just (Solver.Details _ deps) -> Map.keys deps
    Nothing -> []


-- | As Install: write the outline, build the packages, and write the old one back when that fails.
write :: R.Root -> Solver.Env -> Outline.Outline -> Outline.Outline -> Task ()
write root env oldOutline newOutline =
  Task.eio Exit.InstallBadDetails $
  R.withRootLock root $ \writer stuff ->
  do  Outline.write writer root newOutline
      result <- Details.verifyInstall writer root stuff env newOutline
      case result of
        Left exit ->
          do  Outline.write writer root oldOutline
              return (Left exit)

        Right () ->
          return (Right ())
