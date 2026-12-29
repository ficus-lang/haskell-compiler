{-# OPTIONS_GHC -Wall #-}
-- | REG-R1 (docs/notes/REGISTRY.md §2): `install` and `make` with packages from git. An elm.json project without a "firmiana" object
-- goes to Install.run unchanged (and refuses what only Firmiana has: a version, --update, --offline, --locked).
module GitCommands
  ( Args(..)
  , Flags(..)
  , install
  , installYes
  , prepareMake
  )
  where


import qualified Data.Map as Map
import qualified System.IO as IO

import qualified Deps.Registry as Registry
import qualified Deps.Solver as Solver
import qualified Elm.Constraint as Con
import qualified Elm.Outline as Outline
import qualified Elm.Package as Pkg
import qualified Elm.Version as V
import qualified Firmiana.Flags as Flags
import qualified Firmiana.GitPackages as GitPackages
import qualified Firmiana.GitProblem as P
import qualified Firmiana.Lock as Lock
import qualified Install
import qualified Reporting
import qualified Reporting.Doc as D
import qualified Reporting.Exit as Exit
import qualified Reporting.Task as Task
import qualified Root as R


data Args
  = NoArgs
  | Install Pkg.Name
  | InstallVersion Pkg.Name V.Version


data Flags =
  Flags
    { _update :: Bool
    , _offline :: Bool
    }


-- | `make`, before Details.load
prepareMake :: R.Root -> R.Stuff -> Bool -> Bool -> IO (Either P.Problem ())
prepareMake root stuff offline locked =
  do  firmiana <- GitPackages.isFirmianaProject root
      if not firmiana
        then return (if offline || locked then Left (P.NotFirmianaProject "use --offline or --locked") else Right ())
        else
          do  Flags.setOffline offline
              GitPackages.prepare root stuff offline locked


install :: Args -> Flags -> IO ()
install args (Flags update offline) =
  do  maybeRoot <- R.findRoot
      firmiana <- maybe (return False) GitPackages.isFirmianaProject maybeRoot
      case (maybeRoot, firmiana, args) of
        (Just root, True, Install pkg) -> firmianaInstall Reporting.ask root pkg Nothing update offline
        (Just root, True, InstallVersion pkg vsn) -> firmianaInstall Reporting.ask root pkg (Just vsn) update offline
        (_, _, InstallVersion _ _) -> refuse "give a version to `install`"
        _ | update || offline -> refuse "use --update or --offline"
        (_, _, Install pkg) -> Install.run (Install.Install pkg) ()
        (_, _, NoArgs) -> Install.run Install.NoArgs ()


-- | PG-6b: the playground's Add: `install AUTHOR/NAME` with its question answered yes. A Firmiana project first gets the packages of
-- its lock into the cache, as `make` does (the solver reads them there).
installYes :: Pkg.Name -> IO ()
installYes pkg =
  do  maybeRoot <- R.findRoot
      firmiana <- maybe (return False) GitPackages.isFirmianaProject maybeRoot
      case maybeRoot of
        Just root | firmiana ->
          do  stuff <- R.getStuff root
              prepared <- GitPackages.prepare root stuff False False
              case prepared of
                Left problem -> Reporting.attempt Exit.installToReport (return (Left (Exit.InstallGit problem)))
                Right () -> firmianaInstall (\_ -> return True) root pkg Nothing False False

        _ ->
          Install.run (Install.InstallYes pkg) ()


refuse :: String -> IO ()
refuse what =
  Reporting.attempt Exit.installToReport (return (Left (Exit.InstallGit (P.NotFirmianaProject what))))


type Task = Task.Task Exit.Install


firmianaInstall :: (D.Doc -> IO Bool) -> R.Root -> Pkg.Name -> Maybe V.Version -> Bool -> Bool -> IO ()
firmianaInstall ask root pkg given update offline =
  Reporting.attempt Exit.installToReport $ Task.run $
    do  Task.io (Flags.setOffline offline)
        Solver.Env cache manager connection elmRegistry <- Task.eio Exit.InstallBadRegistry Solver.initEnv
        registry <- Task.io (GitPackages.addLocked root elmRegistry)
        let env = Solver.Env cache manager connection registry
        locked <- Task.io (GitPackages.isLocked root pkg)
        oldOutline <- Task.eio Exit.InstallBadOutline (Outline.read root)
        let fromElm = not locked && maybe False (const True) (Registry.getVersions pkg elmRegistry)
        if fromElm then
              case (given, oldOutline) of
                (Just _, _) -> Task.throw (Exit.InstallGit (P.ElmPackageVersion pkg))
                (Nothing, Outline.App outline) -> Install.attemptChanges root ask env oldOutline V.toChars =<< Install.makeAppPlan env pkg outline
                (Nothing, Outline.Pkg outline) -> Install.attemptChanges root ask env oldOutline Con.toChars =<< Install.makePkgPlan env pkg outline
          else case oldOutline of
            Outline.Pkg _ ->
              Task.throw (Exit.InstallGit (P.GitIntoPackage pkg))

            Outline.App outline@(Outline.AppOutline _ _ direct indirect testDirect testIndirect) ->
              do  let current = Map.lookup pkg (Map.unions [ direct, indirect, testDirect, testIndirect ])
                  GitPackages.Fetched vsn entry <- Task.eio Exit.InstallGit (GitPackages.fetchForInstall root pkg given current update offline)
                  let gitEnv = Solver.Env cache manager connection (GitPackages.addVersions [ (pkg, vsn) ] registry)
                  case current of
                    Just old ->
                      if old == vsn then
                        Task.io $
                          do  GitPackages.record root pkg entry
                              putStrLn "It is already installed!"
                      else
                      do  let swap m = if Map.member pkg m then Map.insert pkg vsn m else m
                          let newOutline = Outline.App outline
                                { Outline._app_deps_direct = swap direct, Outline._app_deps_indirect = swap indirect
                                , Outline._app_test_direct = swap testDirect, Outline._app_test_indirect = swap testIndirect }
                          Install.attemptChanges root ask gitEnv oldOutline V.toChars
                            (Install.Changes (Map.singleton pkg (Install.Change old vsn)) newOutline)
                          recordIfThere root pkg vsn entry

                    Nothing ->
                      do  changes <- Install.makeAppPlan gitEnv pkg outline
                          Install.attemptChanges root ask gitEnv oldOutline V.toChars changes
                          recordIfThere root pkg vsn entry


-- | the lock gets the entry once the application has the version (the user may have said no)
recordIfThere :: R.Root -> Pkg.Name -> V.Version -> Lock.Entry -> Task ()
recordIfThere root pkg vsn entry =
  do  read_ <- Task.io (Outline.read root)
      case read_ of
        Right (Outline.App (Outline.AppOutline _ _ direct indirect testDirect testIndirect)) ->
          if Map.lookup pkg (Map.unions [ direct, indirect, testDirect, testIndirect ]) == Just vsn
            then Task.io (GitPackages.record root pkg entry)
            else return ()
        Right (Outline.Pkg _) ->
          return ()
        Left problem ->
          do  Task.io (IO.hPutStrLn IO.stderr "I did not write firmiana.lock: I cannot read elm.json back.")
              Task.throw (Exit.InstallBadOutline problem)
