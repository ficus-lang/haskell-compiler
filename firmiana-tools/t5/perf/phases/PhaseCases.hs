{-# OPTIONS_GHC -fno-full-laziness -fno-cse #-}
module PhaseCases where

-- PERF-cps: the parts of the time that the pilot P-result (firmiana-tests/t5/presult) spends before its first round, each apart.
-- T5_RESULT is "list phase rounds"; the list is presult.py's. The phases: "s" reads the sources only, "i" the interface files,
-- "p" reads and parses the sources, "e" makes the environments too (with the interfaces and the parser once), "r" is the pilot itself.
-- `rounds` repeats the work of the phase, so that two runs give the cost of one round without the start of the program.

import qualified Data.Map.Strict as Map
import qualified System.Environment as Env

import qualified AST.Prim.Module as Module
import qualified AST.Source as Src
import qualified Bytes.Decode as D
import qualified Canonicalize.Environment as Environment
import qualified Canonicalize.Environment.Foreign as Foreign
import qualified Canonicalize.Environment.Local as Local
import qualified Data.ByteString as BS
import qualified Elm.Interface as I
import qualified Elm.ModuleName as ModuleName
import qualified Elm.Package as Pkg
import qualified Firmiana.Flags as Flags
import qualified File
import qualified Parse.Module as Parse
import qualified ResultCases


run :: IO ()
run =
  do  setting <- Env.lookupEnv "T5_RESULT"
      case fmap words setting of
        Just ["-", phase, rounds] ->
          putStrLn ("nothing to do " ++ phase ++ rounds)

        Just [list, phase, rounds] ->
          do  Flags.setKeepModules True
              text <- readFile list
              jobs phase (ResultCases.count rounds) (lines text) Map.empty 0

        _ ->
          ResultCases.run


jobs :: String -> Int -> [String] -> ResultCases.Ifaces -> Int -> IO ()
jobs phase rounds list ifaces n =
  case list of
    [] ->
      putStrLn (phase ++ ": " ++ show n)

    line : rest ->
      case words line of
        ["i", path] ->
          if phase == "i" || phase == "e"
          then
            do  new <- interfaces (if phase == "i" then rounds else 1) path
                jobs phase rounds rest new (n + Map.size new)
          else
            jobs phase rounds rest ifaces n

        ["m", path] ->
          if phase == "i"
          then jobs phase rounds rest ifaces n
          else
            do  source <- File.readUtf8 path
                if phase == "s"
                  then jobs phase rounds rest ifaces (n + BS.length source)
                  else
                    do  k <- parsed phase (if phase == "p" then rounds else 1) rounds source ifaces
                        jobs phase rounds rest ifaces (n + k)

        _ ->
          jobs phase rounds rest ifaces n


interfaces :: Int -> FilePath -> IO ResultCases.Ifaces
interfaces rounds path =
  do  found <- File.readBytes (D.dict32 Module.dName I.dInterface) path
      case found of
        Just new -> if rounds <= 1 then return new else interfaces (rounds - 1) path
        Nothing ->
          do  putStrLn ("no interfaces in " ++ path)
              return Map.empty


parsed :: String -> Int -> Int -> BS.ByteString -> ResultCases.Ifaces -> IO Int
parsed phase again rounds source ifaces =
  do  result <- Parse.fromByteString Parse.Application source
      if again > 1
        then parsed phase (again - 1) rounds source ifaces
        else
          case result of
            Left _ -> return 0
            Right modul ->
              if phase == "e" && all (ResultCases.known ifaces) (Src._imports modul)
              then return (environments rounds modul ifaces 0)
              else return (length (Src._values modul))


environments :: Int -> Src.Module -> ResultCases.Ifaces -> Int -> Int
environments rounds modul ifaces n =
  if rounds <= 0 then n else environments (rounds - 1) modul ifaces (n + environment modul ifaces)


{-# NOINLINE environment #-}
environment :: Src.Module -> ResultCases.Ifaces -> Int
environment modul ifaces =
  let
    home = ModuleName.Canonical Pkg.dummyName (Src.getName modul)
  in
  case ResultCases.result (fmap (\(env, _, _) -> env) (Foreign.createInitialEnv False home ifaces (Src._imports modul) >>= Local.add modul)) of
    Left errors -> length errors
    Right env -> size env


-- enough that Haskell makes every table
size :: Environment.Env -> Int
size (Environment.Env _ vars types ctors binops qvars qtypes qctors) =
  Map.size vars + Map.size types + Map.size ctors + Map.size binops
  + sum (map Map.size (Map.elems qvars)) + sum (map Map.size (Map.elems qtypes)) + sum (map Map.size (Map.elems qctors))
