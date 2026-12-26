{-# OPTIONS_GHC -Wall #-}
{-# LANGUAGE PatternGuards #-}
module Firmiana.Mono.Spec.Externs
  ( externDeclErrors
  , externWhat
  , externPolyMsg
  )
  where


-- Firmiana.Mono.Spec: checks of extern declarations.


import qualified Data.List as List
import qualified Data.Map.Strict as Map
import qualified Firmiana.Mono.Extern as MonoExtern
import qualified Firmiana.Mono.ExternTask as ExternTask
import qualified Firmiana.Mono.FfiMap as FfiMap
import qualified Firmiana.Mono.Io as Io
import qualified AST.Canonical as Can
import Firmiana.Mono.Modules
import qualified Reporting.Annotation as A
import Type.Dump (Ctx(..), defIdOf, defKeyOf, regionText)
import Type.Readout

import Firmiana.Mono.Spec.Base (defNameChars)
import Firmiana.Mono.Spec.Types (mtypeOf)



-- FFI-a1: the externs of the project are checked where they are declared, also when `main` does not reach them (a use reports the
-- same text, once)
externDeclErrors :: [ModuleData] -> [String]
externDeclErrors modules =
  [ msg | (_, what, m, d) <- decls, Just msg <- [check what m d] ]
  ++ [ what ++ ": the C symbol is reserved (" ++ why ++ "): choose another name, or give it a prefix of your own"
     | (sym, what, m, _) <- decls, Just why <- [reservedSymbol sym]
     , not (Io.runtimeOwned sym [ defNameChars d' | d' <- mmDefs m ]) ]     -- IO-a: the externs of Cli and Console are the runtime's
  ++ dupErrors
  where
    -- in source order (module, then position), so that a clash names the first declaration
    decls =
      map snd $ List.sortOn fst
        [ (declOrder cid d, (sym, externWhat cid sym d, m, d))
        | m <- modules, mmProject m, d <- mmDefs m, Just sym <- [MonoExtern.canSymbol d]
        , let cid = defIdOf (mmCtx m) (defKeyOf d) ]
    declOrder cid d =
      ( reverse (drop 1 (dropWhile (/= '.') (reverse cid)))
      , case d of { Can.TypedDef (A.At (A.Region st _) _) _ _ _ _ -> A.toRowCol st; Can.Def (A.At (A.Region st _) _) _ _ -> A.toRowCol st } )
    typeOf m d =
      case Map.lookup (defKeyOf d) (_defs (_typed (mmCtx m))) of
        Just sc | not (MonoExtern.isPolymorphic d), Right mt <- mtypeOf Map.empty sc -> Just mt
        _ -> Nothing
    -- F2 (FFI-a1 review): one C symbol has one C prototype; a second extern of the symbol at another type is refused
    typed = [ (sym, what, mt) | (sym, what, m, d) <- decls, Just mt <- [typeOf m d] ]
    dupErrors =
      [ what ++ ": the C symbol is also declared at another type, `" ++ MonoExtern.display mt0 ++ "` (" ++ what0
          ++ "). One C function has one type: give the second extern its own C symbol"
      | (k, (sym, what, mt)) <- zip [0 :: Int ..] typed
      , Just (_, what0, mt0) <- [List.find (\(s0, _, _) -> s0 == sym) (take k typed)], mt0 /= mt ]
    check what m d
      | MonoExtern.isPolymorphic d = Just (externPolyMsg what)
      | otherwise =
          case Map.lookup (defKeyOf d) (_defs (_typed (mmCtx m))) of
            Just sc | Right mt <- mtypeOf Map.empty sc ->
              if ExternTask.isTaskDef d     -- FFI-e1
                then either Just (const Nothing) (ExternTask.signature what mt)
                else either Just (const Nothing) (FfiMap.signature what mt)     -- FFI-b: vectors, tuple and Maybe results
            _ -> Nothing


-- | F2 (FFI-a1 review): C symbols that would clash with the runtime or with names the C generator writes
reservedSymbol :: String -> Maybe String
reservedSymbol sym
  | "fmn_" `List.isPrefixOf` sym || "FMN_" `List.isPrefixOf` sym = Just "the prefixes fmn_ and FMN_ belong to the Firmiana runtime"
  | numbered "f" = Just "the C generator names functions f<N>_..."
  | numbered "val" = Just "the C generator names values val<N>_..."
  | numbered "g" = Just "the C generator names functions g<N>_..."
  | Just p <- List.find counted ["code", "clo", "entry"] = Just ("the C generator names " ++ p ++ "<N>")
  | otherwise = Nothing
  where
    counted p = case List.stripPrefix p sym of { Just rest -> not (null rest) && all isDigit rest; Nothing -> False }
    isDigit c = c >= '0' && c <= '9'
    numbered p =
      case List.stripPrefix p sym of
        Just rest -> case span isDigit rest of { (ds@(_:_), '_' : _) -> not (null ds); _ -> False }
        Nothing -> False


-- | `the extern `Main.f` (C symbol `f`, declared at 12:1-12:40)`
externWhat :: String -> String -> Can.Def -> String
externWhat cid sym def =
  "the extern `" ++ drop 1 (dropWhile (/= ':') cid) ++ "` (C symbol `" ++ sym ++ "`, declared at " ++ regionText (defRegion def) ++ ")"
  where
    defRegion d = case d of { Can.TypedDef (A.At r _) _ _ _ _ -> r; Can.Def (A.At r _) _ _ -> r }


externPolyMsg :: String -> String
externPolyMsg what =
  what ++ " has type variables in its type: an extern has one type, of C scalars and strings"
