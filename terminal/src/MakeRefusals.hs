{-# OPTIONS_GHC -Wall #-}
module MakeRefusals
  ( isPackage
  , packageProgram
  )
  where


-- Firmiana (COMPAT-2): builds that `make` refuses before it generates anything.


import qualified AST.Prim.Module as Module
import qualified Elm.Details as Details


isPackage :: Details.Details -> Bool
isPackage (Details.Details _ outline _ _ _ _) =
  case outline of
    Details.ValidPkg _ _ _ -> True
    Details.ValidApp _ -> False


-- | #2256: a `main` in a package. A package has no program: building one ended in an internal error ("unable to find ... in
-- elm/kernel") and an empty output file. `generates`: is a program asked for (not --output=/dev/null, not a type dump)?
-- `mains`: the entry modules that have a `main`.
packageProgram :: Details.Details -> Bool -> [Module.Name] -> Maybe String
packageProgram details generates mains =
  case mains of
    name : _ | generates && isPackage details ->
      Just $
        "@@ MAIN IN A PACKAGE\n"
        ++ "The module " ++ Module.toChars name ++ " has a `main`, but this project is a package (\"type\": \"package\" in elm.json), and a\n"
        ++ "program can only be built from an application.\n"
        ++ "\n"
        ++ "Build it from an application that uses the package's source, for example an `examples` directory with an elm.json of\n"
        ++ "its own (\"type\": \"application\", and \"../src\" among its \"source-directories\"). To check that the module compiles,\n"
        ++ "use --output=/dev/null."
    _ -> Nothing
