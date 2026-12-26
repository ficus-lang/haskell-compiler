{-# OPTIONS_GHC -Wall #-}
module AST.Extern
  ( kernelHome
  , sourceBody
  , isExternRef
  , symbolOf
  , calleeId
  , parseCalleeId
  )
  where


-- Firmiana (FFI-a1, docs/FFI-DESIGN.md FFI-D1): an `extern` declaration of a `.fmn` module
--
--     extern "cbrt" cbrt : Float -> Float
--
-- is parsed (Parse.Extern) as the annotated definition `cbrt : Float -> Float; cbrt = Elm.Kernel.FmnExtern.#cbrt`. The body is a
-- kernel reference that no program can write (a `#` cannot start a name), so the canonicalizer accepts it outside a kernel package,
-- the type checker takes the type from the annotation (a kernel reference constrains nothing), and the later stages recognize the
-- definition by its body: the C generator calls the symbol (Firmiana.Mono.Extern), the JavaScript backend refuses it (Nitpick.Extern).


import qualified Data.List as List

import qualified AST.Prim.Module as Module
import qualified AST.Prim.Name as N
import qualified AST.Source as Src
import qualified Reporting.Annotation as A
import qualified String as S


-- | the kernel module of the extern bodies: `Elm.Kernel.FmnExtern`
kernelHome :: String
kernelHome = "FmnExtern"


-- | the body of the definition of an extern with the given C symbol
sourceBody :: A.Region -> String -> Src.Expr
sourceBody region sym =
  A.At region (Src.VarQual Src.LowVar (Module.toPrefix (Module.fromString (S.fromChars ("Elm.Kernel." ++ kernelHome)))) (N.fromString (S.fromChars ('#' : sym))))


-- | the qualified reference is an extern body (only Parse.Extern makes one)
isExternRef :: Module.Prefix -> N.Name -> Bool
isExternRef prefix name =
  S.toChars (Module.prefixToString prefix) == "Elm.Kernel." ++ kernelHome && List.isPrefixOf "#" (N.toChars name)


-- | the C symbol of a kernel reference that is an extern body (Firmiana.Mono.Extern.canSymbol, Nitpick.Extern); FFI-e1: also of an extern
-- task (`#!symbol`, AST.ExternTask)
symbolOf :: Module.Kernel -> N.Name -> Maybe String
symbolOf home n =
  case N.toChars n of
    '#' : '!' : '?' : sym | S.toChars (Module.kernelToString home) == kernelHome -> Just sym     -- FFI-e2: extern task async
    '#' : '!' : sym | S.toChars (Module.kernelToString home) == kernelHome -> Just sym
    '#' : sym | S.toChars (Module.kernelToString home) == kernelHome -> Just sym
    _ -> Nothing


-- | the kernel id of a call of an extern in the monomorphic IR (Firmiana.Mono.Ir.MKernel): `firmiana-ffi:<arity>:<symbol>`
calleeId :: Int -> String -> String
calleeId arity sym = "firmiana-ffi:" ++ show arity ++ ":" ++ sym


-- | the arity and the symbol of such an id
parseCalleeId :: String -> Maybe (Int, String)
parseCalleeId cid =
  case List.stripPrefix "firmiana-ffi:" cid of
    Just rest ->
      case break (== ':') rest of
        (digits@(_ : _), ':' : sym) | all (`elem` "0123456789") digits -> Just (read digits, sym)
        _ -> Nothing
    Nothing -> Nothing
