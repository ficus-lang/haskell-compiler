{-# OPTIONS_GHC -Wall #-}
{-# LANGUAGE OverloadedStrings #-}
-- | PKG-FMN (docs/notes/PKG-FMN.md): what can be wrong with a dependency that has .fmn modules (Firmiana.FmnPackage), and its report.
-- Elm's report of a package that does not build names neither the module nor the error; this one shows the errors as `make` in the
-- package's own folder does.
module Reporting.Exit.FmnPackage
  ( Problem(..)
  , toReport
  )
  where


import qualified AST.Prim.Module as Module
import qualified AST.Prim.Name as N
import qualified Elm.Package as Pkg
import qualified Elm.Version as V
import qualified Reporting.Doc as D
import qualified Reporting.Error as Error
import qualified Reporting.Exit.Help as Help
import qualified Root as R



data Problem
  = BadModules R.Root Error.Module [Error.Module]
  | ImportCycle [Module.Name]
  | MissingExposed Module.Name
  | HasExterns [(Module.Name, N.Name)]


toReport :: Pkg.Name -> V.Version -> Problem -> Help.Report
toReport pkg vsn problem =
  let
    package = D.indent 4 $ D.red $ D.fromChars $ Pkg.toChars pkg ++ " " ++ V.toChars vsn
    author = D.reflow "This is a problem of the package, not of your code. Please tell its author."
  in
  case problem of
    BadModules root e es ->
      Help.docReport "ERROR IN A DEPENDENCY" Nothing
        (D.reflow "I found errors in the modules of a package that your project depends on:")
        [ package
        , Error.toDoc root e es
        , author
        ]

    ImportCycle names ->
      Help.docReport "IMPORT CYCLE IN A DEPENDENCY" Nothing
        (D.reflow "The modules of a package that your project depends on import each other in a cycle:")
        [ package
        , D.indent 4 $ D.vcat $ map D.fromModule names
        , author
        ]

    MissingExposed name ->
      Help.docReport "MISSING MODULE IN A DEPENDENCY" Nothing
        (D.reflow "The \"exposed-modules\" of a package that your project depends on list a module that I cannot use:")
        [ package
        , D.indent 4 $ D.red $ D.fromModule name
        , D.reflow
            "There must be one file for it in the src/ directory of the package, .elm or .fmn, and no other package that this\
            \ package depends on may expose a module of that name."
        , author
        ]

    HasExterns names ->
      Help.docReport "PACKAGE WITH EXTERNS" Nothing
        (D.reflow "A package that your project depends on declares C functions with `extern`:")
        [ package
        , D.indent 4 $ D.vcat $ map externLine names
        , D.reflow
            "Packages cannot do that yet: only the modules of the project itself can have `extern` declarations for now."
        ]


externLine :: (Module.Name, N.Name) -> D.Doc
externLine (home, name) =
  D.red $ D.fromChars $ Module.toChars home ++ "." ++ N.toChars name
