{-# OPTIONS_GHC -Wall #-}
-- | REG-R1 (docs/notes/REGISTRY.md §2): packages from git in a Firmiana application (a firmiana.json, or a "firmiana" object in elm.json).
-- An elm.json project without a "firmiana" object never comes here.
--
-- A git package is put where Elm's packages are (`R.package`: FIRMIANA_HOME/<v>/packages/AUTHOR/NAME/X.Y.Z), so that the solver and
-- Details find and build it unchanged, with a mark `.firmiana-tree` (its commit, its tree hash, whether the tree has a docs.json).
-- Its version is added to the registry in memory (`addLocked`), never to registry.dat. The bare mirror is
-- FIRMIANA_HOME/<v>/git/url/<SHA-256 of the URL>.git (by URL, so that nothing fetched from one place is read for another); git's files
-- and the lock of the mirrors are in FIRMIANA_HOME/<v>/git too. Firmiana.GitPolicy says which names and sources git may supply.
--
-- `make` (`prepare`): every git package of the lock must be in the cache with its tree hash; a missing or changed copy is removed
-- and taken again from git, where the tag must still name the locked commit and the files must have the locked hash. A dependency
-- that neither Elm's registry nor the lock knows is taken from git and added to the lock (not with --locked). No network when the
-- cache is complete; git is needed only to fetch.
module Firmiana.GitPackages
  ( isFirmianaProject
  , addLocked
  , isLocked
  , addVersions
  , prepare
  , Fetched(..)
  , fetchForInstall
  , record
  )
  where


import qualified Control.Exception as E
import qualified Data.ByteString as BS
import qualified Data.ByteString.Char8 as BS8
import qualified Data.Map as Map
import qualified System.Directory as Dir
import qualified System.FileLock as FileLock
import qualified System.FilePath as FP
import System.FilePath ((</>))

import qualified Deps.Registry as Registry
import qualified Elm.Outline as Outline
import qualified Elm.Package as Pkg
import qualified Elm.Version as V
import qualified File
import qualified Firmiana.GitPolicy as Policy
import qualified Firmiana.GitProblem as P
import qualified Firmiana.GitSource as Git
import qualified Firmiana.Lock as Lock
import qualified Firmiana.Manifest as Manifest
import qualified Firmiana.TreeHash as TreeHash
import qualified Root as R



-- THE PROJECT


rootDir :: R.Root -> FilePath
rootDir root =
  FP.takeDirectory (R.elm_json root)


isFirmianaProject :: R.Root -> IO Bool
isFirmianaProject root =
  do  firmianaJson <- Dir.doesFileExist (rootDir root </> "firmiana.json")
      elmJson <- Dir.doesFileExist (rootDir root </> "elm.json")
      if firmianaJson then return True else
        if not elmJson then return False else
          fmap (maybe False (const True)) (Manifest.keptFirmiana (rootDir root </> "elm.json"))


-- | the registry with the versions of the lock (Details.initEnv): the solver and Details then take them from the package cache
addLocked :: R.Root -> Registry.Registry -> IO Registry.Registry
addLocked root registry =
  do  firmiana <- isFirmianaProject root
      if not firmiana then return registry else
        do  lock <- Lock.read (rootDir root)
            return $ case lock of
              Right entries -> addVersions [ (pkg, Lock._version e) | (pkg, e) <- Map.toList (Policy.allowed registry entries) ] registry
              Left () -> registry


-- | has the lock an entry for this package? (then `install` takes it from git, whatever Elm's registry has)
isLocked :: R.Root -> Pkg.Name -> IO Bool
isLocked root pkg =
  do  lock <- Lock.read (rootDir root)
      return (either (const False) (Map.member pkg) lock)


addVersions :: [(Pkg.Name, V.Version)] -> Registry.Registry -> Registry.Registry
addVersions pairs (Registry.Registry count versions) =
  Registry.Registry count (foldl add versions pairs)
  where
    add known (pkg, vsn) =
      case Map.lookup pkg known of
        Nothing -> Map.insert pkg (Registry.KnownVersions vsn []) known
        Just (Registry.KnownVersions newest previous) ->
          if vsn == newest || vsn `elem` previous then known else
            case reverse (sortVersions (vsn : newest : previous)) of
              top : rest -> Map.insert pkg (Registry.KnownVersions top rest) known
              [] -> known

    sortVersions = foldr insertV []
    insertV v [] = [v]
    insertV v (w : ws) = if v <= w then v : w : ws else w : insertV v ws



-- PLACES


data Places =
  Places
    { _cache :: R.PackageCache
    , _gitHome :: FilePath
    }


places :: IO Places
places =
  do  cache <- R.getPackageCache
      let home = FP.takeDirectory (FP.takeDirectory (R.registry cache))
      return (Places cache (home </> "git"))


mirrorOf :: Places -> String -> FilePath
mirrorOf (Places _ gitHome) url =
  gitHome </> "url" </> (TreeHash.hashText url ++ ".git")


scratchOf :: Places -> FilePath
scratchOf (Places _ gitHome) =
  gitHome </> "tmp"


-- | one process at a time works on the mirrors and the git packages of the cache
withGitLock :: Places -> IO a -> IO a
withGitLock (Places _ gitHome) action =
  do  Dir.createDirectoryIfMissing True gitHome
      FileLock.withFileLock (gitHome </> "lock") FileLock.Exclusive (\_ -> action)


urlOf :: Lock.Entry -> String
urlOf entry =
  case Lock._source entry of
    'g' : 'i' : 't' : '+' : url -> url
    other -> other



-- MAKE


-- | before Details.load in `make`: the lock's git packages in the cache, checked; new git dependencies added (not with --locked)
prepare :: R.Root -> R.Stuff -> Bool -> Bool -> IO (Either P.Problem ())
prepare root stuff offline locked =
  do  firmiana <- isFirmianaProject root
      if not firmiana then return (Right ()) else
        do  lockResult <- Lock.read (rootDir root)
            outline <- Outline.read root
            case (lockResult, outline) of
              (Left (), _) -> return (Left P.BadLock)
              (Right lock, Right (Outline.App (Outline.AppOutline _ _ direct indirect testDirect testIndirect))) ->
                do  checked <- Policy.checkLock offline lock
                    case checked of
                      Left problem -> return (Left problem)
                      Right () ->
                        do  pl <- places
                            known <- Registry.read (_cache pl)
                            let deps = Map.toList (Map.unions [ direct, indirect, testDirect, testIndirect ])
                            let inElm pkg = maybe True (\r -> maybe False (const True) (Registry.getVersions pkg r)) known
                            result <- withGitLock pl $ prepareAll pl offline locked inElm lock deps False
                            case result of
                              Left problem -> return (Left problem)
                              Right (newLock, changed) ->
                                do  if newLock /= lock then File.withWriter (\w -> Lock.write w (rootDir root) newLock) else return ()
                                    if changed || newLock /= lock then forgetDetails stuff else return ()
                                    return (Right ())
              _ ->
                return (Right ())


prepareAll :: Places -> Bool -> Bool -> (Pkg.Name -> Bool) -> Lock.Lock -> [(Pkg.Name, V.Version)] -> Bool -> IO (Either P.Problem (Lock.Lock, Bool))
prepareAll pl offline locked inElm lock deps changed =
  case deps of
    [] -> return (Right (lock, changed))
    (pkg, vsn) : more ->
      case filter ((== vsn) . Lock._version) (maybe [] (: []) (Map.lookup pkg lock)) of
        entry : _ ->
          do  result <- ensure pl offline pkg entry
              case result of
                Left problem -> return (Left problem)
                Right extracted -> prepareAll pl offline locked inElm lock more (changed || extracted)
        [] ->
          if inElm pkg then prepareAll pl offline locked inElm lock more changed
          else if locked then return (Left (P.NotLocked pkg vsn))
          else
            do  named <- Policy.checkName offline pkg
                result <- either (return . Left) (\_ -> fetchHelp pl pkg (Policy.defaultUrl pkg) (Just vsn) Nothing offline) named
                case result of
                  Left problem -> return (Left problem)
                  Right (Fetched _ entry) -> prepareAll pl offline locked inElm (Map.insert pkg entry lock) more True


-- | the package of a lock entry in the cache, with its hash: True when it had to be taken from git again
ensure :: Places -> Bool -> Pkg.Name -> Lock.Entry -> IO (Either P.Problem Bool)
ensure pl offline pkg entry =
  do  let dir = R.package (_cache pl) pkg (Lock._version entry)
      good <- cachedOk dir entry
      if good then return (Right False) else
        do  removeTree dir
            git <- Git.findGit
            case git of
              Nothing -> return (Left P.GitMissing)
              Just g ->
                do  commit <- lockedCommit g pl offline pkg entry
                    case commit of
                      Left problem -> return (Left problem)
                      Right () ->
                        do  result <- readAndHash g pl pkg (urlOf entry) (Lock._version entry) (Lock._commit entry)
                            case result of
                              Left problem -> return (Left problem)
                              Right (entries, tree) ->
                                if tree /= Lock._tree entry
                                  then return (Left (P.TreeDiffers pkg (Lock._version entry) (urlOf entry) (Lock._tree entry) tree))
                                  else writeTree dir entry entries >> return (Right True)


-- | the locked commit in the mirror: online, the tag must still name it (MOVED TAG, MISSING TAG); offline, the mirror must have it
lockedCommit :: Git.Git -> Places -> Bool -> Pkg.Name -> Lock.Entry -> IO (Either P.Problem ())
lockedCommit g pl offline pkg entry =
  do  let vsn = Lock._version entry
      let url = urlOf entry
      let mirror = mirrorOf pl url
      have <- Git.hasCommit g (scratchOf pl) mirror (Lock._commit entry)
      if offline
        then return (if have then Right () else Left (P.OfflineMissing pkg vsn))
        else
          do  tags <- Git.remoteTags g (scratchOf pl) url
              case tags of
                Left (Git.Failure args err) -> return (Left (P.GitFailed pkg url args err))
                Right ts ->
                  case Git.findTag ts vsn of
                    Nothing -> return (Left (P.MissingTag pkg vsn url (Git.versionTags ts)))
                    Just tag
                      | Git._commit tag /= Lock._commit entry ->
                          return (Left (P.MovedTag pkg vsn url (Lock._commit entry) (Git._commit tag)))
                      | have -> return (Right ())
                      | otherwise -> fetchInto g pl pkg url tag



-- INSTALL


data Fetched =
  Fetched V.Version Lock.Entry


-- | `install AUTHOR/NAME [X.Y.Z]`: the version (given, else the one the application has, else the newest tag), its commit
-- checked against the lock (MOVED TAG unless --update), its files hashed and put in the cache. The lock is written by `record`.
fetchForInstall :: R.Root -> Pkg.Name -> Maybe V.Version -> Maybe V.Version -> Bool -> Bool -> IO (Either P.Problem Fetched)
fetchForInstall root pkg given current update offline =
  do  lockResult <- Lock.read (rootDir root)
      case lockResult of
        Left () -> return (Left P.BadLock)
        Right lock ->
          do  checkedLock <- Policy.checkLock offline lock
              checked <- either (return . Left) (\_ -> Policy.checkName offline pkg) checkedLock
              case checked of
                Left problem -> return (Left problem)
                Right () ->
                  do  pl <- places
                      let url = maybe (Policy.defaultUrl pkg) urlOf (Map.lookup pkg lock)
                      withGitLock pl $ fetchHelp pl pkg url (maybe current Just given) (if update then Nothing else Map.lookup pkg lock) offline


fetchHelp :: Places -> Pkg.Name -> String -> Maybe V.Version -> Maybe Lock.Entry -> Bool -> IO (Either P.Problem Fetched)
fetchHelp pl pkg url wanted lockedEntry offline =
  do  git <- Git.findGit
      case git of
        Nothing -> return (Left P.GitMissing)
        Just g ->
          do  let mirror = mirrorOf pl url
              mirrorThere <- Dir.doesFileExist (mirror </> "HEAD")
              tagsResult <-
                if offline
                  then if mirrorThere then Git.remoteTags g (scratchOf pl) mirror else return (Right [])
                  else Git.remoteTags g (scratchOf pl) url
              case tagsResult of
                Left (Git.Failure args err) -> return (Left (P.GitFailed pkg url args err))
                Right tags ->
                  case (wanted, Git.versionTags tags) of
                    (Nothing, []) -> return (Left (if offline then P.OfflineMissing pkg V.one else P.NoVersionTags pkg url))
                    (Just vsn, versions) -> fetchVersion g pl pkg url tags vsn versions lockedEntry offline
                    (Nothing, newest : versions) -> fetchVersion g pl pkg url tags newest (newest : versions) lockedEntry offline


fetchVersion :: Git.Git -> Places -> Pkg.Name -> String -> [Git.Tag] -> V.Version -> [V.Version] -> Maybe Lock.Entry -> Bool -> IO (Either P.Problem Fetched)
fetchVersion g pl pkg url tags vsn versions lockedEntry offline =
  case Git.findTag tags vsn of
    Nothing ->
      return (Left (if offline then P.OfflineMissing pkg vsn else P.MissingTag pkg vsn url versions))
    Just tag ->
      if moved lockedEntry then return (Left (P.MovedTag pkg vsn url (maybe "" Lock._commit lockedEntry) (Git._commit tag))) else
          do  have <- Git.hasCommit g (scratchOf pl) (mirrorOf pl url) (Git._commit tag)
              fetched <- if have then return (Right ()) else
                           if offline then return (Left (P.OfflineMissing pkg vsn)) else fetchInto g pl pkg url tag
              case fetched of
                Left problem -> return (Left problem)
                Right () ->
                  do  result <- readAndHash g pl pkg url vsn (Git._commit tag)
                      case result of
                        Left problem -> return (Left problem)
                        Right (entries, tree) ->
                          if differs lockedEntry tree then return (Left (P.TreeDiffers pkg vsn url (maybe "" Lock._tree lockedEntry) tree)) else
                              do  let entry = Lock.Entry vsn (Lock.gitSource url) (Git._commit tag) tree
                                  let dir = R.package (_cache pl) pkg vsn
                                  good <- cachedOk dir entry
                                  if good then return () else removeTree dir >> writeTree dir entry entries
                                  return (Right (Fetched vsn entry))


  where
    sameVersion = maybe False (\entry -> Lock._version entry == vsn)
    moved e = sameVersion e && maybe False (\entry -> Lock._commit entry /= Git._commit tag') e
    differs e tree = sameVersion e && maybe False (\entry -> Lock._tree entry /= tree) e
    tag' = maybe (Git.Tag "" "") id (Git.findTag tags vsn)


-- | after `install`: the entry in the lock; the project's details are made again when the lock changed
record :: R.Root -> Pkg.Name -> Lock.Entry -> IO ()
record root pkg entry =
  do  lockResult <- Lock.read (rootDir root)
      let lock = either (const Map.empty) id lockResult
      let newLock = Map.insert pkg entry lock
      if newLock == lock then return () else
        do  File.withWriter (\w -> Lock.write w (rootDir root) newLock)
            stuff <- R.getStuff root
            forgetDetails stuff



-- GIT


fetchInto :: Git.Git -> Places -> Pkg.Name -> String -> Git.Tag -> IO (Either P.Problem ())
fetchInto g pl pkg url tag =
  do  let mirror = mirrorOf pl url
      made <- Git.ensureMirror g (scratchOf pl) mirror
      fetched <- either (return . Left) (const (Git.fetchTag g (scratchOf pl) mirror url (Git._name tag))) made
      case fetched of
        Left (Git.Failure args err) -> return (Left (P.GitFailed pkg url args err))
        Right () ->
          do  have <- Git.hasCommit g (scratchOf pl) mirror (Git._commit tag)
              return $ if have then Right () else
                Left (P.GitFailed pkg url [ "fetch", url, Git._name tag ] ("the tag no longer names commit " ++ Git._commit tag ++ " (it moved while I fetched it)"))


readAndHash :: Git.Git -> Places -> Pkg.Name -> String -> V.Version -> String -> IO (Either P.Problem ([TreeHash.Entry], String))
readAndHash g pl pkg url vsn commit =
  do  result <- Git.readTree g (scratchOf pl) (mirrorOf pl url) commit
      return $ case result of
        Right entries
          | "elm.json" `notElem` map TreeHash._path entries ->
              Left (P.BadTree pkg vsn "" "has no elm.json at the root of the repository (a package with a firmiana.json alone comes later)")
          | otherwise -> Right (entries, TreeHash.hash entries)
        Left (Git.TreeGit (Git.Failure args err)) -> Left (P.GitFailed pkg (mirrorOf pl url) args err)
        Left (Git.TreeSymlink path) -> Left (P.BadTree pkg vsn path "is a symbolic link")
        Left (Git.TreeMode path mode) -> Left (P.BadTree pkg vsn path ("has the git mode " ++ mode ++ ", which is not a file"))
        Left (Git.TreePath path why) -> Left (P.BadTree pkg vsn path ("is refused: " ++ why))
        Left Git.TreeCorrupt -> Left (P.BadTree pkg vsn "" "could not be read from git (the output of git cat-file was not what I expected)")



-- THE CACHE


markOf :: FilePath -> FilePath
markOf dir =
  dir </> ".firmiana-tree"


-- | is the cached copy this entry's, file for file? A symbolic link anywhere in it (or in its place) says no.
cachedOk :: FilePath -> Lock.Entry -> IO Bool
cachedOk dir entry =
  do  linked <- TreeHash.hasLink dir
      there <- if linked then return False else Dir.doesFileExist (markOf dir)
      if not there then return False else
        do  mark <- BS.readFile (markOf dir)
            case lines (BS8.unpack mark) of
              [ 'c':'o':'m':'m':'i':'t':' ' : commit, 't':'r':'e':'e':' ' : tree, 'd':'o':'c':'s':' ' : docs ] ->
                if commit == Lock._commit entry && tree == Lock._tree entry
                  then
                    do  now <- TreeHash.hashFolder dir (docs == "yes")
                        return (now == tree)
                  else return False
              _ ->
                return False


writeTree :: FilePath -> Lock.Entry -> [TreeHash.Entry] -> IO ()
writeTree dir entry entries =
  do  Dir.createDirectoryIfMissing True dir
      mapM_ (\(TreeHash.Entry path bytes) ->
               do  let full = dir </> path
                   Dir.createDirectoryIfMissing True (FP.takeDirectory full)
                   BS.writeFile full bytes) entries
      let docs = any ((== "docs.json") . TreeHash._path) entries
      BS.writeFile (markOf dir) (BS8.pack ("commit " ++ Lock._commit entry ++ "\ntree " ++ Lock._tree entry ++ "\ndocs " ++ (if docs then "yes" else "no") ++ "\n"))


removeTree :: FilePath -> IO ()
removeTree dir =
  do  link <- TreeHash.isLink dir
      if link then Dir.removeFile dir else     -- the link, never what it points to
        do  there <- Dir.doesDirectoryExist dir
            if there then Dir.removeDirectoryRecursive dir else return ()


-- | the project's details are made again at the next load (a package's files changed under the same version)
forgetDetails :: R.Stuff -> IO ()
forgetDetails stuff =
  E.catch (Dir.removeFile (R.details stuff)) (\e -> const (return ()) (e :: E.IOException))
