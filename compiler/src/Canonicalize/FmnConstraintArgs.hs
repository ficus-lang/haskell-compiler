module Canonicalize.FmnConstraintArgs
  ( check
  )
  where


-- Firmiana (fix/elm-mode): the D10 case 2225 rule for `.fmn` modules only. An alias argument that cannot satisfy a
-- constrained parameter (`type alias A appendable = { a : appendable }` used as `A Int`) is BAD TYPE ARGUMENT.
-- Elm 0.19.3 accepts it, so a `.elm` module does too: the kind check of Canonicalize.Type leaves the rule out, and this
-- pass runs it after the module was canonicalized, over the same types and with the same regions as that kind check
-- (aliases, custom types, annotations of top-level and let definitions, ports).


import qualified AST.Source as Src
import qualified Canonicalize.Environment as Env
import qualified Canonicalize.Kind as Kind
import qualified Canonicalize.Type as Type
import qualified Reporting.Annotation as A
import qualified Reporting.Error.Canonicalize as Error
import qualified Reporting.Result as Result



check :: Env.Env -> Src.Module -> Result.Result i w Error.Error ()
check env (Src.Module _ _ _ _ values unions aliases _ effects) =
  do  mapM_ (\(A.At region (Src.Alias _ _ body)) -> checkGroup env region [body]) aliases
      mapM_ (\(A.At region (Src.Union _ _ ctors)) -> checkGroup env region (concatMap snd ctors)) unions
      mapM_ (\(A.At _ (Src.Value _ _ body maybeType)) -> checkAnnotation env maybeType >> checkExpr env body) values
      case effects of
        Src.Ports ports -> mapM_ (\(Src.Port _ tipe) -> checkAnnotation env (Just tipe)) ports
        _ -> Result.ok ()


checkAnnotation :: Env.Env -> Maybe Src.Type -> Result.Result i w Error.Error ()
checkAnnotation env maybeType =
  case maybeType of
    Nothing -> Result.ok ()
    Just tipe@(A.At region _) -> checkGroup env region [tipe]


checkGroup :: Env.Env -> A.Region -> [Src.Type] -> Result.Result i w Error.Error ()
checkGroup env region srcTypes =
  do  types <- traverse (Type.canonicalize env) srcTypes
      case Kind.checkTypesFmn types of
        Nothing -> Result.ok ()
        Just problem -> Result.throw (Error.KindProblem region problem)


-- the annotations of the let definitions in an expression
checkExpr :: Env.Env -> Src.Expr -> Result.Result i w Error.Error ()
checkExpr env (A.At _ expr) =
  let go = checkExpr env in
  case expr of
    Src.List es -> mapM_ go es
    Src.Negate e -> go e
    Src.Binops ops e -> mapM_ (go . fst) ops >> go e
    Src.Lambda _ e -> go e
    Src.Call f args -> go f >> mapM_ go args
    Src.If branches e -> mapM_ (\(c, b) -> go c >> go b) branches >> go e
    Src.Let defs e -> mapM_ (checkDef env . A.toValue) defs >> go e
    Src.Case e branches -> go e >> mapM_ (go . snd) branches
    Src.Access e _ -> go e
    Src.Update _ fields -> mapM_ (go . snd) fields
    Src.Record fields -> mapM_ (go . snd) fields
    Src.Tuple a b cs -> go a >> go b >> mapM_ go cs
    _ -> Result.ok ()


checkDef :: Env.Env -> Src.Def -> Result.Result i w Error.Error ()
checkDef env def =
  case def of
    Src.Define _ _ body maybeType -> checkAnnotation env maybeType >> checkExpr env body
    Src.Destruct _ body -> checkExpr env body
