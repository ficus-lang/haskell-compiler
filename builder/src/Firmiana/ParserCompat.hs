{-# OPTIONS_GHC -Wall #-}
module Firmiana.ParserCompat
  ( exposedFor
  , hidden
  )
  where


-- Firmiana COMPAT-a (item C1): elm/parser 1.0.0 has the module Parser.Advanced but does not expose it, and the overlay of elm/parser
-- (overlay/FmnOverlayParser.elm, decision L33) imports it. In a build to C the package's module is made public when it is not,
-- for the overlay alone: a module of the program that imports it is answered as by Elm (module not found).


import Data.IORef (IORef, newIORef, readIORef, writeIORef)
import qualified Data.Map.Strict as Map
import System.IO.Unsafe (unsafePerformIO)

import qualified AST.Prim.Module as Module
import qualified Elm.Package as Pkg
import qualified String as S


{-# NOINLINE added #-}
added :: IORef Bool
added =
  unsafePerformIO (newIORef False)


advanced :: String
advanced = "Parser.Advanced"


-- | the exposed modules of a package as the dependents of a build to C (`keep`) see them
exposedFor :: Bool -> Pkg.Name -> Map.Map Module.Name () -> IO (Map.Map Module.Name ())
exposedFor keep pkg exposed =
  let name = Module.fromString (S.fromChars advanced)
  in
  if keep && Pkg.toChars pkg == "elm/parser" && not (Map.member name exposed)
    then do { writeIORef added True; return (Map.insert name () exposed) }
    else return exposed


-- | is this module of this package public only for the overlay?
hidden :: Pkg.Name -> Module.Name -> IO Bool
hidden pkg name =
  do  yes <- readIORef added
      return (yes && Pkg.toChars pkg == "elm/parser" && Module.toChars name == advanced)
