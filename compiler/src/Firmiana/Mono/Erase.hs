{-# OPTIONS_GHC -Wall #-}
{-# LANGUAGE PatternGuards #-}
module Firmiana.Mono.Erase
  ( eraseOn
  , markErased
  , TypeRep(..)
  , Reps
  , repsOf
  , erasedField
  , isErased
  , eraseStats
  , peelPattern
  , bytesDecoderId
  , bytesDecoderKernels
  )
  where


-- Firmiana ERASE-1 (docs/ERASE-1-NOTE.md): a type with exactly one constructor of exactly one argument is held as that argument in the C
-- output, as Elm does in JavaScript with --optimize.
--
-- The decision is made once per program, for each type definition and not for each use: `markErased` writes the field's type into the
-- type's `UnionShape` (`usErased`). The class of `T a` is then the class of the field with the arguments put in, as for a type alias
-- (Spec.Types.classOfT and classOfM), the specializer drops the constructor where it is applied, matched or used as a function, and
-- no later pass sees it. The exact type keeps its name, so the members of the type, the keys and Debug.toString are unchanged.
--
-- FIRMIANA_NO_ERASE=1 turns it off: no type is marked, and every function here gives what the compiler did before.


import qualified Data.Map.Strict as Map
import qualified Data.Set as Set
import System.Environment (lookupEnv)
import System.IO.Unsafe (unsafePerformIO)

import qualified AST.Canonical as Can
import qualified AST.Prim.Name as N
import qualified AST.Prim.TypeName as T
import Firmiana.Mono.Class (MType(..))
import Firmiana.Mono.Effects (Manager(..), kernelTypeIds)
import Firmiana.Mono.Ir (UnionShape(..))
import Firmiana.Mono.RowShape (rowSlot, substShape)
import Firmiana.Mono.VDom (vdomTypeNames)
import qualified Reporting.Annotation as A
import Type.Dump (moduleChars)


{-# NOINLINE eraseOn #-}
eraseOn :: Bool
eraseOn = unsafePerformIO (fmap (/= Just "1") (lookupEnv "FIRMIANA_NO_ERASE"))



-- THE DECISION


-- | the types of the program with the erased ones marked
markErased :: [Manager] -> Map.Map String UnionShape -> Map.Map String UnionShape
markErased managers unions
  | not eraseOn = unions
  | otherwise = Map.mapWithKey (\tid u -> if Set.member tid erased then u { usErased = fmap snd (wrapper u) } else u) unions
  where
    fields = Map.fromList [ (tid, f) | (tid, u) <- Map.toList unions, Set.notMember tid boxed, Just (_, f) <- [wrapper u] ]
    erased = Set.fromList [ tid | tid <- Map.keys fields, ends fields tid ]
    boxed = Set.fromList (knownToC ++ concat [ [ mgHome m ++ "." ++ n | Just n <- [mgCmd m, mgSub m] ] | m <- managers ])


-- the one constructor and its one argument
wrapper :: UnionShape -> Maybe (String, MType)
wrapper u =
  case usCtors u of
    [(c, _, [f])] -> Just (c, f)
    _ -> Nothing


-- | the types with one constructor of one argument that the runtime or the C generator makes or takes apart itself (and, for safety,
-- every type that is an object of the runtime, whatever its declaration says); the command and subscription types of the effect
-- managers are in `markErased`: the leaf of a manager holds a reference
knownToC :: [String]
knownToC =
  [ "elm/core:Elm.JsArray.JsArray"     -- `JsArray a = JsArray a`: runtime/fmn_jsarray.h
  , "elm/time:Time.Posix"              -- `Time.now millisToPosix`: runtime/fmn_sched.h calls the function and stores a reference
  , "elm/core:String.String", "elm/json:Json.Encode.Value", "elm/json:Json.Decode.Value", "elm/json:Json.Decode.Decoder"
  , "elm/bytes:Bytes.Bytes", "elm/regex:Regex.Regex", "elm/file:File.File"
  ] ++ kernelTypeIds ++ vdomTypeNames


-- What a type with one field stands for, when the chain of fields is followed with the parameters as symbols
data End
  = Stop            -- a type whose class does not depend on the chain (an object, a scalar, a function, a record, a tuple)
  | Param Int       -- the parameter with this number
  | Never           -- no end: the chain comes back to a type on it


-- | does the chain of `tid` end, and not in an extensible record? The chain of a type is the same at every use (only a parameter at its
-- end is another type), so it is followed once, with the parameters as symbols: it has no end exactly when it comes to a type while
-- that type is being followed. Of the types whose chain has no end only those that it comes back to must stay boxed (a type that
-- leads into such a ring holds a boxed type). With them boxed every other chain ends: a chain without end has a ring.
--
-- An extensible record has the layout of its row, which a shape does not know: such a type stays boxed too.
ends :: Map.Map String MType -> String -> Bool
ends fields tid =
  case follow [tid] (fields Map.! tid) of
    Right Stop -> True
    Right (Param _) -> True
    Right Never -> False
    Left ring -> ring /= tid
  where
    -- Left: the type at which the chain closes, "#row" for an extensible record (which is the end of the chain of `tid` itself)
    follow path t =
      case t of
        TyCon ('#' : ds) [] | [(i, "")] <- reads ds -> Right (Param i)
        TyCon u args | Just f <- Map.lookup u fields ->
          if u `elem` path then Left u
          else
            do  end <- follow (u : path) f
                case end of
                  Param i | a : _ <- drop i args -> follow path a
                          | otherwise -> Right Stop
                  _ -> Right end
        TyRecord fs | any ((== rowSlot) . fst) fs -> Right Never
        _ -> Right Stop



-- CLASSES


-- | what the specializer and the C generator must know of a type to give its class
data TypeRep
  = RepObject              -- a reference (also the mark that a sized type is the overlay's, under `sized:<type id>`)
  | RepEnum                -- every constructor without arguments
  | RepErased MType        -- the class of this type, with the arguments put in (`TyCon "#<i>" []`)


type Reps = Map.Map String TypeRep


-- | the table: which names are enumerations, then the erased types
repsOf :: Map.Map String Bool -> Map.Map String UnionShape -> Reps
repsOf enums unions =
  Map.union (Map.mapMaybe (fmap RepErased . usErased) unions) (Map.map (\e -> if e then RepEnum else RepObject) enums)


-- | the constructor and the field of an exact type that is erased
erasedField :: Map.Map String UnionShape -> MType -> Maybe (String, MType)
erasedField unions t =
  case t of
    TyCon tid args
      | Just u <- Map.lookup tid unions, Just f <- usErased u, (c, _, _) : _ <- usCtors u -> Just (c, substShape args f)
    _ -> Nothing


isErased :: Map.Map String UnionShape -> String -> Bool
isErased unions tid =
  case Map.lookup tid unions >>= usErased of
    Just _ -> True
    Nothing -> False


-- | FIRMIANA_ERASE_STATS: the types with one constructor of one argument and what became of each
eraseStats :: Map.Map String UnionShape -> [String]
eraseStats unions =
  [ (if isErased unions tid then "erased " else "boxed ") ++ tid | (tid, u) <- Map.toList unions, Just _ <- [wrapper u] ]



-- PATTERNS


-- | `C p` of an erased type is `p`, at any depth of such constructors
peelPattern :: Map.Map String UnionShape -> Can.Pattern -> Can.Pattern
peelPattern unions pat@(A.At _ p) =
  case p of
    Can.PCtor { Can._p_home = h, Can._p_type = t, Can._p_args = [arg] }
      | isErased unions (moduleChars h ++ "." ++ N.toChars (T.nameToName t)) -> peelPattern unions (Can._arg arg)
    _ -> pat



-- elm/bytes


-- | the overlay of Bytes.Decode gets at the function of a decoder through two kernels: the constructor and the field
bytesDecoderId :: String
bytesDecoderId = "elm/bytes:Bytes.Decode.Decoder"


bytesDecoderKernels :: [String]
bytesDecoderKernels = [ "author/project:FmnOverlayBytes.wrap", "author/project:FmnOverlayBytes.unwrap" ]
