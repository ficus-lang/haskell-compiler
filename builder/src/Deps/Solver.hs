{-# LANGUAGE OverloadedStrings, TemplateHaskell #-}
module Deps.Solver
  ( Solver
  , Result(..)
  , Connection(..)
  --
  , Details(..)
  , verify
  --
  , AppSolution(..)
  , addToApp
  --
  , Env(..)
  , initEnv
  )
  where


import Control.Monad (foldM)
import qualified Data.Map as Map
import qualified Data.Map.Utils as Map
import qualified System.Directory as Dir
import System.FilePath ((</>))

import qualified Crash
import qualified ThreadSafe.Fork as Fork

import qualified Deps.Registry as Registry
import qualified Deps.Website as Website
import qualified Elm.Constraint as C
import qualified Elm.Package as Pkg
import qualified Elm.Outline as Outline
import qualified Elm.Version as V
import qualified Firmiana.KeepJson as KeepJson
import qualified File
import qualified Firmiana.Flags as Flags
import qualified Http
import qualified Json.Decode as D
import qualified Reporting.Exit as Exit
import qualified Root as R



-- SOLVER


-- T5-A1r: a first order step type (rank 1, so it can be translated to Firmiana). A solution (Found) carries the way to resume
-- the search for the next one.


newtype Solver a =
  Solver (State -> IO (Step a))


data Step a
  = Found State a (Backtrack a)
  | Back State
  | Stop Exit.Solver


type Backtrack a =
  State -> IO (Step a)


run :: Solver a -> State -> IO (Step a)
run (Solver solver) state =
  solver state


data State =
  State
    { _cache :: R.PackageCache
    , _connection :: Connection
    , _registry :: Registry.Registry
    , _constraints :: Map.Map (Pkg.Name, V.Version) Constraints
    }


data Constraints =
  Constraints
    { _elm :: C.Constraint
    , _deps :: Map.Map Pkg.Name C.Constraint
    }


data Connection
  = Online Http.Manager
  | Offline



-- RESULT


data Result a
  = Ok a
  | NoSolution
  | NoOfflineSolution
  | Err Exit.Solver



-- VERIFY -- used by Elm.Details


data Details =
  Details V.Version (Map.Map Pkg.Name C.Constraint)


verify :: R.PackageCache -> Connection -> Registry.Registry -> Map.Map Pkg.Name C.Constraint -> IO (Result (Map.Map Pkg.Name Details))
verify cache connection registry constraints =
  R.withRegistryLock cache $ \writer ->
    do  step <- run (try writer constraints) (State cache connection registry Map.empty)
        return $
          case step of
            Found s a _ -> Ok (Map.mapWithKey (addDeps s) a)
            Back _      -> noSolution connection
            Stop e      -> Err e


addDeps :: State -> Pkg.Name -> V.Version -> Details
addDeps (State _ _ _ constraints) name vsn =
  case Map.lookup (name, vsn) constraints of
    Just (Constraints _ deps) -> Details vsn deps
    Nothing                   -> $(Crash.crash 'addDeps) "compiler bug"


noSolution :: Connection -> Result a
noSolution connection =
  case connection of
    Online _ -> NoSolution
    Offline -> NoOfflineSolution



-- ADD TO APP - used in Install


data AppSolution =
  AppSolution
    { _old :: Map.Map Pkg.Name V.Version
    , _new :: Map.Map Pkg.Name V.Version
    , _app :: Outline.AppOutline
    }


addToApp :: R.PackageCache -> Connection -> Registry.Registry -> Pkg.Name -> Outline.AppOutline -> IO (Result AppSolution)
addToApp cache connection registry pkg outline@(Outline.AppOutline _ _ direct indirect testDirect testIndirect) =
  R.withRegistryLock cache $ \writer ->
  let
    allIndirects = Map.union indirect testIndirect
    allDirects = Map.union direct testDirect
    allDeps = Map.union allDirects allIndirects

    attempt toConstraint deps =
      try writer (Map.insert pkg C.anything (Map.map toConstraint deps))
    solver =
      oneOf
        ( attempt C.exactly allDeps )
        [ attempt C.exactly allDirects
        , attempt C.untilNextMinor allDirects
        , attempt C.untilNextMajor allDirects
        , attempt (\_ -> C.anything) allDirects
        ]
  in
  do  step <- run solver (State cache connection registry Map.empty)
      return $
        case step of
          Found s a _ -> Ok (toApp s pkg outline allDeps a)
          Back _      -> noSolution connection
          Stop e      -> Err e


toApp :: State -> Pkg.Name -> Outline.AppOutline -> Map.Map Pkg.Name V.Version -> Map.Map Pkg.Name V.Version -> AppSolution
toApp (State _ _ _ constraints) pkg (Outline.AppOutline elm srcDirs direct indirect testDirect _) old solved =
  let
    new = KeepJson.solution (Map.union direct indirect) solved
    -- INTEG-40: an indirect elm/json stays indirect, needed or not
    json = Map.intersection new (Map.intersection indirect (Map.singleton Pkg.json ()))
    d   = Map.intersection new (Map.insert pkg V.one direct)
    i   = Map.difference (Map.union (getTransitive constraints new (Map.toList d) Map.empty) json) d
    td  = Map.intersection new (Map.delete pkg testDirect)
    ti  = Map.difference new (Map.unions [d,i,td])
  in
  AppSolution old new (Outline.AppOutline elm srcDirs d i td ti)


getTransitive :: Map.Map (Pkg.Name, V.Version) Constraints -> Map.Map Pkg.Name V.Version -> [(Pkg.Name,V.Version)] -> Map.Map Pkg.Name V.Version -> Map.Map Pkg.Name V.Version
getTransitive constraints solution unvisited visited =
  case unvisited of
    [] ->
      visited

    info@(pkg,vsn) : infos ->
      if Map.member pkg visited
      then getTransitive constraints solution infos visited
      else
        let
          newDeps = _deps ($(Map.require 'getTransitive) info constraints toChars)
          newUnvisited = Map.toList (Map.intersection solution (Map.difference newDeps visited))
          newVisited = Map.insert pkg vsn visited
        in
        getTransitive constraints solution infos $
          getTransitive constraints solution newUnvisited newVisited
  where
    toChars (pkg, vsn) =
      Pkg.toChars pkg ++ "@" ++ V.toChars vsn



-- TRY


try :: File.Writer R.PACKAGES -> Map.Map Pkg.Name C.Constraint -> Solver (Map.Map Pkg.Name V.Version)
try writer constraints =
  exploreGoals writer (Goals constraints Map.empty)



-- EXPLORE GOALS


data Goals =
  Goals
    { _pending :: Map.Map Pkg.Name C.Constraint
    , _solved :: Map.Map Pkg.Name V.Version
    }


exploreGoals :: File.Writer R.PACKAGES -> Goals -> Solver (Map.Map Pkg.Name V.Version)
exploreGoals writer (Goals pending solved) =
  case Map.minViewWithKey pending of
    Nothing ->
      return solved

    Just ((name, constraint), otherPending) ->
      do  let goals1 = Goals otherPending solved
          let addVsn = addVersion writer goals1 name
          (v,vs) <- getRelevantVersions name constraint
          goals2 <- oneOf (addVsn v) (map addVsn vs)
          exploreGoals writer goals2


addVersion :: File.Writer R.PACKAGES -> Goals -> Pkg.Name -> V.Version -> Solver Goals
addVersion writer (Goals pending solved) name version =
  do  (Constraints elm deps) <- getConstraints writer name version
      if C.goodElm elm
        then
          do  newPending <- foldM (addConstraint solved) pending (Map.toList deps)
              return (Goals newPending (Map.insert name version solved))
        else
          backtrack


addConstraint :: Map.Map Pkg.Name V.Version -> Map.Map Pkg.Name C.Constraint -> (Pkg.Name, C.Constraint) -> Solver (Map.Map Pkg.Name C.Constraint)
addConstraint solved unsolved (name, newConstraint) =
  case Map.lookup name solved of
    Just version ->
      if C.satisfies newConstraint version
      then return unsolved
      else backtrack

    Nothing ->
      case Map.lookup name unsolved of
        Nothing ->
          return $ Map.insert name newConstraint unsolved

        Just oldConstraint ->
          case C.intersect oldConstraint newConstraint of
            Nothing ->
              backtrack

            Just mergedConstraint ->
              if oldConstraint == mergedConstraint
              then return unsolved
              else return (Map.insert name mergedConstraint unsolved)



-- GET RELEVANT VERSIONS


getRelevantVersions :: Pkg.Name -> C.Constraint -> Solver (V.Version, [V.Version])
getRelevantVersions name constraint =
  Solver $ \state@(State _ _ registry _) ->
    return $
      case Registry.getVersions name registry of
        Just (Registry.KnownVersions newest previous) ->
          case filter (C.satisfies constraint) (newest:previous) of
            []   -> Back state
            v:vs -> Found state (v,vs) noMore

        Nothing ->
          Back state



-- GET CONSTRAINTS


getConstraints :: File.Writer R.PACKAGES -> Pkg.Name -> V.Version -> Solver Constraints
getConstraints writer pkg vsn =
  Solver $ \state@(State cache connection registry cDict) ->
    do  let key = (pkg, vsn)
        case Map.lookup key cDict of
          Just cs ->
            return (Found state cs noMore)

          Nothing ->
            do  let toNewState cs = State cache connection registry (Map.insert key cs cDict)
                let home = R.package cache pkg vsn
                let path = home </> "elm.json"
                outlineExists <- File.exists path
                if outlineExists
                  then
                    do  bytes <- File.readUtf8 path
                        result <- D.fromByteString constraintsDecoder bytes
                        case result of
                          Right cs ->
                            case connection of
                              Online _ ->
                                return (Found (toNewState cs) cs noMore)

                              Offline ->
                                do  srcExists <- Dir.doesDirectoryExist (R.package cache pkg vsn </> "src")
                                    if srcExists
                                      then return (Found (toNewState cs) cs noMore)
                                      else return (Back state)

                          Left _ ->
                            do  File.remove path
                                return (Stop (Exit.SolverBadCacheData pkg vsn))
                  else
                    case connection of
                      Offline ->
                        return (Back state)

                      Online manager ->
                        do  let url = Website.metadata pkg vsn "elm.json"
                            result <- Http.get manager url [] id (return . Right)
                            case result of
                              Left httpProblem ->
                                return (Stop (Exit.SolverBadHttp pkg vsn httpProblem))

                              Right body ->
                                do  conResult <- D.fromByteString constraintsDecoder body
                                    case conResult of
                                      Right cs ->
                                        do  Dir.createDirectoryIfMissing True home
                                            File.writeUtf8 writer path body
                                            return (Found (toNewState cs) cs noMore)

                                      Left _ ->
                                        return (Stop (Exit.SolverBadHttpData pkg vsn url))


constraintsDecoder :: D.Decoder () Constraints
constraintsDecoder =
  do  outline <- D.mapError (const ()) Outline.decoder
      case outline of
        Outline.Pkg (Outline.PkgOutline _ _ _ _ _ deps _ elmConstraint) ->
          return (Constraints elmConstraint deps)

        Outline.App _ ->
          D.failure ()



-- ENVIRONMENT


data Env =
  Env R.PackageCache Http.Manager Connection Registry.Registry


initEnv :: IO (Either Exit.RegistryProblem Env)
initEnv =
  do  mvar  <- Fork.fork_ Http.getManager
      cache <- R.getPackageCache
      offline <- Flags.getOffline     -- REG-R1: `--offline` asks no server
      R.withRegistryLock cache $ \writer ->
        do  maybeRegistry <- Registry.read cache
            manager       <- Fork.await mvar

            case maybeRegistry of
              _ | offline ->
                return $ Right $ Env cache manager Offline (maybe (Registry.Registry 0 Map.empty) id maybeRegistry)

              Nothing ->
                do  eitherRegistry <- Registry.fetch writer manager cache
                    case eitherRegistry of
                      Right latestRegistry ->
                        return $ Right $ Env cache manager (Online manager) latestRegistry

                      Left problem ->
                        return $ Left $ problem

              Just cachedRegistry ->
                do  eitherRegistry <- Registry.update writer manager cache cachedRegistry
                    case eitherRegistry of
                      Right latestRegistry ->
                        return $ Right $ Env cache manager (Online manager) latestRegistry

                      Left _ ->
                        return $ Right $ Env cache manager Offline cachedRegistry



-- INSTANCES


instance Functor Solver where
  fmap func solver =
    Solver $ \state ->
      fmapStep func <$> run solver state


fmapStep :: (a -> b) -> Step a -> Step b
fmapStep func step =
  case step of
    Found state a back -> Found state (func a) (\s -> fmapStep func <$> back s)
    Back state         -> Back state
    Stop problem       -> Stop problem


instance Applicative Solver where
  pure a =
    Solver $ \state -> return (Found state a noMore)

  (<*>) solverFunc solverArg =
    do  func <- solverFunc
        arg <- solverArg
        return (func arg)


instance Monad Solver where
  (>>=) solverA callback =
    Solver $ \state ->
      run solverA state >>= bindStep callback


-- run the callback on a solution; if it fails, resume the first search for its next solution
bindStep :: (a -> Solver b) -> Step a -> IO (Step b)
bindStep callback step =
  case step of
    Found state a back ->
      run (callback a) state >>= orElse (\s -> back s >>= bindStep callback)

    Back state ->
      return (Back state)

    Stop problem ->
      return (Stop problem)


-- when a search has no more solutions, try the other one from the state it left
orElse :: Backtrack a -> Step a -> IO (Step a)
orElse other step =
  case step of
    Found state a back ->
      return (Found state a (\s -> back s >>= orElse other))

    Back state ->
      other state

    Stop problem ->
      return (Stop problem)


noMore :: Backtrack a
noMore state =
  return (Back state)


oneOf :: Solver a -> [Solver a] -> Solver a
oneOf solver solvers =
  case solvers of
    [] ->
      solver

    s:ss ->
      Solver $ \state0 ->
        run solver state0 >>= orElse (run (oneOf s ss))


backtrack :: Solver a
backtrack =
  Solver noMore
