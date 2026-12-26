{-# OPTIONS_GHC -Wall #-}
{-# LANGUAGE PatternGuards #-}
module Firmiana.Mono.Spec.KernelResult
  ( overrideKernelClass
  , isFixedCall
  )
  where


-- Firmiana.Mono.Spec: the result classes of kernel functions whose result type the recorder cannot give when the kernel is called directly
-- in a package body (`let (a, b, c) = Elm.Kernel.Parser.findSubString ...`: the pattern variables are generalized variables there).


import qualified AST.Canonical as Can
import qualified AST.Prim.Name as N
import qualified AST.Prim.Module as Module
import qualified String
import qualified Reporting.Annotation as A
import Firmiana.Mono.Class
import Firmiana.Mono.Ir
import Firmiana.Mono.Kernel (directKernelIds)


overrideKernelClass :: String -> MExpr -> MExpr
overrideKernelClass name (MExpr c node) =
  MExpr (maybe c id (lookup name table)) node


-- | a direct call of one of these: its type is free in the source, but it has one representation (Spec.DestructPoly does not
-- rewrite a let of it)
isFixedCall :: Can.Expr -> Bool
isFixedCall (A.At _ e) =
  case e of
    Can.Call (A.At _ (Can.VarKernel home name)) _ ->
      any (\cid -> maybe False (const True) (lookup cid table)) (directKernelIds (String.toChars (Module.kernelToString home)) (N.toChars name))
    _ -> False


table :: [(String, Class)]
table =
  [ ("elm/parser:Parser.Advanced.findSubString", CStruct [CI64, CI64, CI64]), ("elm/parser:Parser.Advanced.isSubString", CStruct [CI64, CI64, CI64])
  , ("elm/parser:Parser.Advanced.consumeBase", CStruct [CI64, CI64]), ("elm/parser:Parser.Advanced.consumeBase16", CStruct [CI64, CI64]) ]
