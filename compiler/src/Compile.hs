{-# OPTIONS_GHC -Wall -fno-warn-unused-do-bind #-}
module Compile
  ( Artifacts(..)
  , compile
  , compileTyped
  , compileWith
  , compileTypedWith
  , compileJs
  , canonicalize
  , typeCheckTyped
  )
  where


import qualified Data.Map as Map
import qualified Data.Set as Set
import qualified Data.NonEmptyList as NE
import qualified Data.OneOrMore as OneOrMore
import qualified Firmiana.Timings as Timings
import qualified Reporting.Error.Canonicalize as CanonicalizeError

import qualified AST.Source as Src
import qualified AST.Canonical as Can
import qualified AST.Constraints as Constraints
import qualified AST.Derive as Derive
import qualified AST.Members as AMembers
import qualified AST.Optimized as Opt
import qualified AST.Prim.Module as Module
import qualified AST.Prim.Name as N
import qualified Canonicalize.Module as Canonicalize
import qualified Canonicalize.Mode as Mode
import qualified Elm.Interface as I
import qualified Firmiana.JsElab as JsElab
import qualified Firmiana.JsVecElab as JsVecElab
import qualified Firmiana.JsElab.Types as JsTypes
import qualified Firmiana.Flags as Flags
import qualified Firmiana.Mono.Sized as Sized
import qualified Firmiana.WideLit as WideLit
import qualified Elm.Package as Pkg
import qualified Nitpick.PatternMatches as PatternMatches
import qualified Optimize.Module as Optimize
import qualified Reporting.Annotation as A
import qualified Reporting.Error as E
import qualified String as S
import qualified Reporting.Error.Type as Error
import qualified Reporting.Result as R
import qualified Reporting.Render.Type.Localizer as Localizer
import qualified Type.Constrain.Module as Type
import qualified Type.Members as Members
import qualified Type.Requirements as Requirements
import qualified Nitpick.Constraints as NitpickConstraints
import qualified Type.Readout as Readout
import qualified Type.Recorder as Recorder
import qualified Type.Solve as Type
import qualified Type.Store as Store
import Type.Type (Check)


-- COMPILE


data Artifacts =
  Artifacts
    { _modul :: Can.Module
    , _types :: Map.Map N.Name Can.Annotation
    , _graph :: Opt.LocalGraph
    }


compile :: Pkg.Name -> Map.Map Module.Name I.Interface -> Src.Module -> Either E.Error Artifacts
compile =
  compileWith Mode.elm


-- | Firmiana: the mode tells a `.fmn` module from a `.elm` one and lets the ports carry the Firmiana payload types (E3c;
-- Canonicalize.Mode; Build.compile gives it)
compileWith :: Mode.Mode -> Pkg.Name -> Map.Map Module.Name I.Interface -> Src.Module -> Either E.Error Artifacts
compileWith mode pkg ifaces modul =
  do  canonical   <- Timings.timed "module: canonicalize" (\_ -> canonicalize mode pkg ifaces modul)
      annotations0 <- Timings.timed "module: type check" (\_ -> typeCheck ifaces modul canonical)
      ()          <- wideLiterals ifaces modul canonical
      ()          <- Timings.timed "module: pattern checks" (\_ -> nitpick canonical)
      objects0    <- Timings.timed "module: optimize" (\_ -> optimize modul annotations0 canonical)
      let (annotations, objects) = markCustomOperators (Localizer.fromModule modul) canonical annotations0 objects0
      return (Artifacts canonical annotations objects)



-- Firmiana: the same phases with the type recorder switched on. The extra
-- result holds the type of every expression and pattern node.
compileTyped :: Pkg.Name -> Map.Map Module.Name I.Interface -> Src.Module -> Either E.Error (Artifacts, Readout.Typed)
compileTyped =
  compileTypedWith Mode.elm


compileTypedWith :: Mode.Mode -> Pkg.Name -> Map.Map Module.Name I.Interface -> Src.Module -> Either E.Error (Artifacts, Readout.Typed)
compileTypedWith mode pkg ifaces modul =
  do  canonical   <- Timings.timed "module: canonicalize" (\_ -> canonicalize mode pkg ifaces modul)
      (annotations0, typed) <- Timings.timed "module: type check" (\_ -> typeCheckTyped ifaces modul canonical)
      ()          <- wideLiteralsAt typed (WideLit.literals canonical)
      ()          <- Timings.timed "module: pattern checks" (\_ -> nitpick canonical)
      objects0    <- Timings.timed "module: optimize" (\_ -> optimize modul annotations0 canonical)
      let (annotations, objects) = markCustomOperators (Localizer.fromModule modul) canonical annotations0 objects0
      return (Artifacts canonical annotations objects, typed)



-- Firmiana (JS-d1): `compile` for a build to JavaScript.  A module that the JavaScript output would refuse (or that calls a
-- constrained function) is type checked again with the recorder, and its objects are made from the elaborated module
-- (Firmiana.JsElab); the canonical module, the annotations and so the interface are those of `compile`.  Every other module
-- (every Elm module) gets exactly what `compile` gives.
compileJs :: Mode.Mode -> Pkg.Name -> Map.Map Module.Name I.Interface -> Src.Module -> Either E.Error Artifacts
compileJs mode pkg ifaces modul =
  do  canonical   <- canonicalize mode pkg ifaces modul
      annotations0 <- typeCheck ifaces modul canonical
      ()          <- nitpick canonical
      objects0    <- optimizeWith True modul annotations0 canonical
      let localizer = Localizer.fromModule modul
      let (annotations, objects@(Opt.LocalGraph _ nodes _)) = markCustomOperators localizer canonical annotations0 objects0
      let table = Members.toTable ifaces canonical
      -- (JS-c2) a module that uses the overlay's Vector picks the element kind of each kernel use (Firmiana.JsVecElab)
      let vec = JsVecElab.needed ifaces canonical
      if not (JsElab.needed (NitpickConstraints.constrainedNodes nodes) table canonical)
        then
          if not vec then return (Artifacts canonical annotations objects) else
            do  (_, typed) <- typeCheckTyped ifaces modul canonical
                objectsV <- optimizeWith True modul annotations0 (JsVecElab.rewrite ifaces typed canonical)
                let (_, objectsV1) = markCustomOperators localizer canonical annotations0 objectsV
                return (Artifacts canonical annotations objectsV1)
        else
          do  (_, typed) <- typeCheckTyped ifaces modul canonical
              let result = JsElab.elaborate table (JsElab.unionsOf ifaces canonical) annotations0 typed canonical
              let elaborated = if vec then JsVecElab.rewrite ifaces typed (JsElab._module result) else JsElab._module result
              objects1 <- optimizeWith True modul annotations0 elaborated
              -- the flag of the solver stays when a use at a custom type was not elaborated, or when none was found
              -- (JS-d3) an unresolved use is refused also where the solver did not flag one (an operator at a variable of an
              -- inferred definition without the member: `x / y`)
              let annotations1
                    | JsElab._unresolved result = Map.insert Constraints.customOperators (Can.Forall Map.empty Can.TUnit) annotations0
                    | JsElab._customUses result == 0 = annotations0
                    | otherwise = Map.delete Constraints.customOperators annotations0
              -- (JS-d3, rule 5) an inferred definition that got its hidden parameters loses its refusal marker (A5a D6)
              let annotations2 = foldr Map.delete annotations1 (JsElab._inferred result)
              -- (JS-d3, scope 5) a module that defines `eq` is no longer refused as a whole: `==` was elaborated, and
              -- Generate checks the polymorphic uses (Firmiana.JsEqCheck)
              let (_, objects2) = markCustomOperatorsWith False localizer canonical annotations2 objects1
              return (Artifacts canonical annotations (JsElab.stamp (Can._name canonical) (JsElab._refusals result) (JsElab._facts result) objects2))



-- PHASES


canonicalize :: Mode.Mode -> Pkg.Name -> Map.Map Module.Name I.Interface -> Src.Module -> Either E.Error Can.Module
canonicalize mode pkg ifaces modul =
  case snd $ R.run $ Canonicalize.canonicalizeWith mode pkg ifaces modul of
    Right canonical ->
      Right canonical

    Left errors ->
      Left $ E.BadNames errors


-- Firmiana (ATTACH A2): the solver gets the table of the members the module can see, and the annotation of a
-- constrained definition becomes its constrained scheme (Type.Members, AST.Constraints)
typeCheck :: Map.Map Module.Name I.Interface -> Src.Module -> Can.Module -> Either E.Error (Map.Map N.Name Can.Annotation)
typeCheck ifaces modul canonical =
  case Store.run (checkShapes canonical (Type.runWith (Members.toTable ifaces canonical) (Requirements.kindsOf canonical) =<< Type.constrain Nothing canonical)) of
    Right annotations ->
      Right (Map.union (Members.wrapAnnotations canonical annotations) (Members.embedded ifaces))

    Left errors ->
      Left (E.BadTypes (Localizer.fromModule modul) errors)


typeCheckTyped :: Map.Map Module.Name I.Interface -> Src.Module -> Can.Module -> Either E.Error (Map.Map N.Name Can.Annotation, Readout.Typed)
typeCheckTyped ifaces modul canonical =
  case Store.run (typeCheckTypedM ifaces canonical) of
    Right result ->
      Right result

    Left errors ->
      Left (E.BadTypes (Localizer.fromModule modul) errors)


typeCheckTypedM :: Map.Map Module.Name I.Interface -> Can.Module -> Check (Either (NE.List Error.Error) (Map.Map N.Name Can.Annotation, Readout.Typed))
typeCheckTypedM ifaces canonical =
  do  recorder <- Recorder.new
      constraint <- Type.constrain (Just recorder) canonical
      result <- checkShapes canonical (Type.runWith (Members.toTable ifaces canonical) (Requirements.kindsOf canonical) constraint)
      case result of
        Left errors ->
          return (Left errors)

        Right annotations ->
          do  typed <- Readout.readout recorder
              return (Right (Map.union (Members.wrapAnnotations canonical annotations) (Members.embedded ifaces), typed))


-- Firmiana (ATTACH A3): a module that uses operators at a custom type gets a marker node in its object graph (the
-- JavaScript output refuses it, Nitpick.Constraints); the annotation the solver made for the marker is dropped
markCustomOperators :: Localizer.Localizer -> Can.Module -> Map.Map N.Name Can.Annotation -> Opt.LocalGraph -> (Map.Map N.Name Can.Annotation, Opt.LocalGraph)
markCustomOperators =
  markCustomOperatorsWith True


markCustomOperatorsWith :: Bool -> Localizer.Localizer -> Can.Module -> Map.Map N.Name Can.Annotation -> Opt.LocalGraph -> (Map.Map N.Name Can.Annotation, Opt.LocalGraph)
markCustomOperatorsWith eqRefused localizer canonical@(Can.Module home _ _ _ _ _ _ _) annotations1 objects =
  markCustomOperators1 eqRefused canonical (Map.filterWithKey (\name _ -> Derive.markerText name == Nothing) annotations1)
    (NitpickConstraints.markSelectors (NitpickConstraints.markInferred localizer home annotations1 objects))     -- Firmiana (A5a, D6; A5b; A5c B3)
  -- Firmiana (A4a): the markers of the `derive` lines (Canonicalize.Derive) stay in the object graph, not in the interface


markCustomOperators1 :: Bool -> Can.Module -> Map.Map N.Name Can.Annotation -> Opt.LocalGraph -> (Map.Map N.Name Can.Annotation, Opt.LocalGraph)
markCustomOperators1 eqRefused (Can.Module home _ _ decls _ _ _ _) annotations objects@(Opt.LocalGraph main nodes fields) =
  if Map.member Constraints.customOperators annotations || (eqRefused && definesEq)
    then
      ( Map.delete Constraints.customOperators annotations
      , Opt.LocalGraph main (Map.insert (Opt.Global home Constraints.customOperators) (Opt.Define Opt.Unit Set.empty) nodes) fields
      )
    else
      (annotations, objects)
  where
    -- `==` and `/=` stay structural in the JavaScript output, so a module that defines an `eq` member is refused
    -- there (used or not, like a constrained function)
    definesEq =
      any (\def -> fmap snd (AMembers.split (Members.nameOf def)) == Just eqName) (Members.defsOf decls)
    eqName = N.fromString (S.fromChars "eq")

-- Firmiana (ATTACH A3): a well known member with the wrong type is reported before anything else is checked
checkShapes :: Can.Module -> Check (Either (NE.List Error.Error) a) -> Check (Either (NE.List Error.Error) a)
checkShapes canonical check =
  case Members.shapeErrors canonical of
    e:es -> return (Left (NE.List e es))
    [] -> check


-- | W64-LIT (Firmiana.WideLit): a literal of 2^63 or more is an error unless it is a `Word64`. The types are asked for only when
-- there is such a literal. (A build to JavaScript accepts them all, as before: firmianaChecks is off.)
wideLiterals :: Map.Map Module.Name I.Interface -> Src.Module -> Can.Module -> Either E.Error ()
wideLiterals ifaces modul canonical =
  case WideLit.literals canonical of
    found@(_:_) | Flags.firmianaChecks () ->
      do  (_, typed) <- typeCheckTyped ifaces modul canonical
          wideLiteralsAt typed found
    _ -> Right ()


wideLiteralsAt :: Readout.Typed -> [(A.Region, Int)] -> Either E.Error ()
wideLiteralsAt typed found =
  case WideLit.errors (\t -> JsTypes.sizedOf t == Just Sized.U64) typed found of
    r:rs | Flags.firmianaChecks () ->
      Left (E.BadNames (foldl (\es x -> OneOrMore.more es (tooLarge x)) (tooLarge r) rs))
    _ -> Right ()
  where
    tooLarge = OneOrMore.one . CanonicalizeError.IntegerTooLarge


nitpick :: Can.Module -> Either E.Error ()
nitpick canonical =
  case PatternMatches.check canonical of
    Right () ->
      Right ()

    Left errors ->
      Left (E.BadPatterns errors)


optimize :: Src.Module -> Map.Map N.Name Can.Annotation -> Can.Module -> Either E.Error Opt.LocalGraph
optimize =
  optimizeWith False


-- | Firmiana (JS-b): `js` for a build to JavaScript (the port converters of `Word64`, Optimize.Port)
optimizeWith :: Bool -> Src.Module -> Map.Map N.Name Can.Annotation -> Can.Module -> Either E.Error Opt.LocalGraph
optimizeWith js modul annotations canonical =
  case snd $ R.run $ Optimize.optimizeWith js annotations canonical of
    Right localGraph ->
      Right localGraph

    Left errors ->
      Left (E.BadMains (Localizer.fromModule modul) errors)
