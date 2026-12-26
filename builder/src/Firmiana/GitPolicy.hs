{-# OPTIONS_GHC -Wall #-}
-- | REG-R1b (docs/notes/REG-R1-REVIEW.md, B1 and B2): what git may supply. A git package is put where Elm's packages are, for every
-- project of this home, so:
--
-- * never a name of Elm's: the authors elm and elm-explorations, the names of Elm's package registry and of the kit (the core
--   packages that come with the compiler). Names are compared without ASCII case (`Elm/json` and `elm/json` are one repository on
--   GitHub and one folder on Windows and macOS). The registry is the cached one; with none cached it is fetched, and with
--   `--offline` nothing is taken from git.
-- * in R1 (no "sources" table) a lock entry's source is exactly `git+https://github.com/AUTHOR/NAME` of its own name.
--
-- The checks of a lock come before anything is read into or removed from the package cache.
module Firmiana.GitPolicy
  ( defaultUrl
  , checkLock
  , checkName
  , allowed
  )
  where


import qualified Data.Char as Char
import qualified Data.Map as Map
import qualified Data.Set as Set

import qualified Deps.Registry as Registry
import qualified Deps.Solver as Solver
import qualified Elm.Package as Pkg
import qualified Firmiana.CorePackages as CorePackages
import qualified Firmiana.GitProblem as P
import qualified Firmiana.Lock as Lock
import qualified Root as R



-- | where a package's repository is: GitHub, by its name (tests change the URL with git's url.<base>.insteadOf)
defaultUrl :: Pkg.Name -> String
defaultUrl pkg =
  "https://github.com/" ++ Pkg.toUrl pkg


-- | every entry of the lock: Left for the first that git must not supply, or whose source is not its own repository
checkLock :: Bool -> Lock.Lock -> IO (Either P.Problem ())
checkLock offline lock =
  let entries = Map.toList lock in
  case entries of
    [] ->
      return (Right ())

    (first, _) : _ ->
      case [ pkg | (pkg, _) <- entries, reservedAuthor pkg ] of
        pkg : _ ->
          return (Left (P.ElmFromGit pkg))

        [] ->
          case [ (pkg, Lock._source e) | (pkg, e) <- entries, not (ownSource pkg e) ] of
            (pkg, source) : _ ->
              return (Left (P.ForeignSource pkg source (Lock.gitSource (defaultUrl pkg))))

            [] ->
              do  result <- elmNames offline first
                  return $ case result of
                    Left problem -> Left problem
                    Right names ->
                      case [ pkg | (pkg, _) <- entries, isListed names pkg ] of
                        pkg : _ -> Left (P.ElmFromGit pkg)
                        [] -> Right ()


-- | a name that is about to be taken from git
checkName :: Bool -> Pkg.Name -> IO (Either P.Problem ())
checkName offline pkg =
  if reservedAuthor pkg then return (Left (P.ElmFromGit pkg)) else
    do  result <- elmNames offline pkg
        return $ case result of
          Left problem -> Left problem
          Right names -> if isListed names pkg then Left (P.ElmFromGit pkg) else Right ()


-- | the entries that may join the registry in memory (commands that do not call `checkLock` see a refused entry as not there)
allowed :: Registry.Registry -> Lock.Lock -> Lock.Lock
allowed registry lock =
  if Map.null lock then lock else
    let names = listed registry in
    Map.filterWithKey (\pkg e -> not (reservedAuthor pkg) && ownSource pkg e && not (isListed names pkg)) lock


ownSource :: Pkg.Name -> Lock.Entry -> Bool
ownSource pkg entry =
  Lock._source entry == Lock.gitSource (defaultUrl pkg)


reservedAuthor :: Pkg.Name -> Bool
reservedAuthor pkg =
  takeWhile (/= '/') (lower (Pkg.toChars pkg)) `elem` [ "elm", "elm-explorations" ]


isListed :: Set.Set String -> Pkg.Name -> Bool
isListed names pkg =
  Set.member (lower (Pkg.toChars pkg)) names


-- | the names of the registry and of the kit, in lower case
listed :: Registry.Registry -> Set.Set String
listed (Registry.Registry _ versions) =
  Set.fromList (map lower (map Pkg.toChars (Map.keys versions) ++ map CorePackages._name CorePackages.corePackages))


lower :: String -> String
lower =
  map (\c -> if Char.isAsciiUpper c then Char.chr (Char.ord c + 32) else c)


-- | `listed` of the cached registry; fetched when none is cached and the run is online. `pkg` is named when there is none.
elmNames :: Bool -> Pkg.Name -> IO (Either P.Problem (Set.Set String))
elmNames offline pkg =
  do  cache <- R.getPackageCache
      cached <- Registry.read cache
      case cached of
        Just registry ->
          return (Right (listed registry))

        Nothing ->
          if offline then return (Left (P.NoElmList pkg)) else
            do  env <- Solver.initEnv
                return $ case env of
                  Right (Solver.Env _ _ _ registry) -> Right (listed registry)
                  Left _ -> Left (P.NoElmList pkg)
