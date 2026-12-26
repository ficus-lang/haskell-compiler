{-# OPTIONS_GHC -Wall #-}
module AST.KernelDebug (debugKernel) where

-- Firmiana (DBG-1): `Elm.Kernel.Debug.toString` and `Elm.Kernel.Debug.log` written in a package body (elm-explorations/test)
-- are aliases of `Debug.toString` and `Debug.log`: they are typed, recorded and specialized as those are.

import qualified Data.Map.Strict as Map

import qualified AST.Canonical as Can
import qualified AST.Prim.Module as Module
import qualified AST.Prim.Name as N
import qualified AST.Prim.TypeName as T
import qualified AST.Prim.TypeVar as TV
import qualified Elm.ModuleName as ModuleName
import qualified String


-- | the name of the `Debug` function and its type, when the expression is one of the two kernels
debugKernel :: Can.Expr_ -> Maybe (N.Name, Can.Annotation)
debugKernel e =
  case e of
    Can.VarKernel home name
      | String.toChars (Module.kernelToString home) == "Debug" ->
          case N.toChars name of
            "toString" -> Just (name, forallA (Can.TLambda a str))
            "log" -> Just (name, forallA (Can.TLambda str (Can.TLambda a a)))
            _ -> Nothing
    _ -> Nothing
  where
    a = Can.TVar TV.a
    str = Can.TType ModuleName.string T.string []
    forallA = Can.Forall (Map.singleton TV.a ())
