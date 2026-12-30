{-# LANGUAGE OverloadedStrings #-}
module Init
  ( run
  )
  where


import Prelude hiding (init)
import qualified Data.Map as Map
import qualified System.Directory as Dir

import qualified File

import qualified Deps.Solver as Solver
import qualified Elm.Outline as Outline
import qualified InitFiles
import qualified Reporting
import qualified Reporting.Doc as D
import qualified Reporting.Exit as Exit
import qualified Root as R



-- RUN


run :: () -> InitFiles.Flags -> IO ()
run () flags =
  Reporting.attempt Exit.initToReport $
  do  exists <- (||) <$> Dir.doesFileExist "elm.json" <*> Dir.doesFileExist "firmiana.json"   -- FFI-a2
      if exists
        then return (Left Exit.InitAlreadyExists)
        else
          do  approved <- Reporting.ask question
              if approved
                then init flags
                else
                  do  putStrLn "Okay, I did not make any changes!"
                      return (Right ())


question :: D.Doc
question =
  D.stack
    [ D.fillSep
        ["Hello!"
        ,"Firmiana","projects","always","start","with","an",D.green "elm.json","file."
        ,"I","can","create","them!"
        ]
    , D.reflow
        "Now you may be wondering, what will be in this file? How do I add Firmiana files to\
        \ my project? How do I see it in the browser? How will my code grow? Do I need\
        \ more directories? What about tests? Etc."
    , D.fillSep
        ["Check","out",D.cyan "<https://firmiana-lang.org/guide/01-quickstart#start-a-project>"
        ,"for","all","the","answers!"
        ]
    , "Knowing all that, would you like me to create an elm.json file now? [Y/n]: "
    ]



-- INIT


init :: InitFiles.Flags -> IO (Either Exit.Init ())
init flags =
  do  eitherEnv <- Solver.initEnv
      case eitherEnv of
        Left problem ->
          return (Left (Exit.InitRegistryProblem problem))

        Right (Solver.Env cache _ connection registry) ->
          do  result <- Solver.verify cache connection registry defaults
              case result of
                Solver.Err exit ->
                  return (Left (Exit.InitSolverProblem exit))

                Solver.NoSolution ->
                  return (Left (Exit.InitNoSolution (Map.keys defaults)))

                Solver.NoOfflineSolution ->
                  return (Left (Exit.InitNoOfflineSolution (Map.keys defaults)))

                Solver.Ok details ->
                  let
                    solution = Map.map (\(Solver.Details vsn _) -> vsn) details
                    directs = Map.intersection solution defaults
                    indirects = Map.difference solution defaults
                  in
                  do  File.withWriter $ \writer ->
                        do  root <- R.pwd
                            Dir.createDirectoryIfMissing True (R.src root)
                            Outline.write writer root (InitFiles.outline flags directs indirects)
                      -- DX0: src/Main.fmn and .gitignore of an application (InitFiles)
                      written <- InitFiles.writeStarter flags "."
                      putStrLn ("Okay, I created " ++ concatMap (\f -> f ++ ", ") written ++ "elm.json. Now read that link!")
                      return (Right ())
  where
    defaults = InitFiles.defaults flags
