{-# OPTIONS_GHC -Wall #-}
{-# LANGUAGE PatternGuards #-}
module Firmiana.JsElab.When
  ( needed
  )
  where


-- Firmiana.JsElab: whether a module needs elaboration.


import qualified Data.Map as Map
import qualified AST.Canonical as Can
import qualified AST.Constraints as Constraints
import qualified AST.Optimized as Opt
import qualified AST.Prim.Name as N
import qualified Reporting.Annotation as A

import Firmiana.JsElab.Base (fromChars)
import Firmiana.JsElab.Types (children)



-- WHEN


-- | does the JavaScript output need the elaboration of this module?  Only when it would refuse the module today (one of
-- its nodes is refused) or when the module calls a constrained function (its scheme is a `$where` scheme).  An Elm
-- module has neither, so its objects are the ones `Compile.compile` makes (risk 4).
needed :: [Opt.Global] -> Map.Map String (Map.Map N.Name (Maybe Can.Annotation)) -> Can.Module -> Bool
needed refused table (Can.Module _ _ _ decls _ _ _ _) =
  -- (JS-d3, scope 5) a module that sees a type with its own `eq` writes the facts of Firmiana.JsEqCheck
  not (null refused) || any defUses (defsOf decls) || any (Map.member (fromChars "eq")) (Map.elems table)
  where
    defUses def =
      case def of
        Can.Def _ _ body -> usesWrapped body
        Can.TypedDef _ _ _ body _ -> usesWrapped body


usesWrapped :: Can.Expr -> Bool
usesWrapped (A.At _ expr) =
  case expr of
    Can.VarForeign _ _ (Can.Forall _ t) -> Constraints.isWrapped t
    Can.VarOperator _ _ _ (Can.Forall _ t) -> Constraints.isWrapped t
    Can.Binop _ _ _ (Can.Forall _ t) l r -> Constraints.isWrapped t || usesWrapped l || usesWrapped r
    _ -> any usesWrapped (children expr)


defsOf :: Can.Decls -> [Can.Def]
defsOf decls =
  case decls of
    Can.Declare d rest -> d : defsOf rest
    Can.DeclareRec d ds rest -> d : ds ++ defsOf rest
    Can.SaveTheEnvironment -> []
