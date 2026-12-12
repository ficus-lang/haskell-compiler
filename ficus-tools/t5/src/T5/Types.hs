{-# LANGUAGE LambdaCase #-}
-- | Types of expressions. GHC 9.10 expands `do` blocks while type checking, so HIE files have no type for a `do` node
-- (nor for applications, which HIE never records). The leaves do have their instantiated types, so the type of the
-- node is computed from them: no inference, only application of known function types.
module T5.Types (exprType, stmtType, expand, subst, resultAfter, MonadSource(..), doMonad, isListTy, isStringTy, isCharTy) where

import qualified Data.Map.Strict as Map

import GHC.Hs
import GHC.Types.Name.Occurrence (occNameString)
import GHC.Types.Name.Reader (rdrNameOcc)
import GHC.Types.SrcLoc

import T5.Fixity
import T5.Front
import T5.Project


-- | Expand type synonyms at the head.
expand :: Project -> Ty -> Ty
expand p t = case t of
  TyCon c as
    | Just (vs, rhs) <- lookupSyn p c, length as >= length vs ->
        let (now, later) = splitAt (length vs) as
        in expand p (applyTy (subst (Map.fromList (zip vs now)) rhs) later)
    -- synonyms of the libraries
    | nrOcc c `elem` ["Size", "Vertex", "Key"], Just m <- nrMod c, any (\q -> take (length q) m == q) ["Data.Map", "Data.Set", "Data.IntMap", "Data.IntSet", "Data.Graph"] -> TyCon (NameRef (Just "GHC.Types") "Int" 0) []
    | nrOcc c `elem` ["String", "FilePath"], fmap (take 4) (nrMod c) == Just "GHC." -> TyCon (NameRef (Just "GHC.Types") "List" 0) [charTy]
    | nrOcc c == "IOError", fmap (take 4) (nrMod c) == Just "GHC." -> TyCon c { nrOcc = "IOException" } []
  _ -> t
  where
    charTy = TyCon (NameRef (Just "GHC.Types") "Char" 0) []


applyTy :: Ty -> [Ty] -> Ty
applyTy t [] = t
applyTy t ys = case t of
  TyCon c xs -> TyCon c (xs ++ ys)
  TyApp f xs -> TyApp f (xs ++ ys)
  _ -> TyApp t ys


subst :: Map.Map String Ty -> Ty -> Ty
subst s = go
  where
    go = \case
      TyVar v -> Map.findWithDefault (TyVar v) (nrOcc v) s
      TyCon c as -> TyCon c (map go as)
      TyApp f as -> applyTy (go f) (map go as)
      TyFun a b -> TyFun (go a) (go b)
      TyForall v t -> TyForall v (go t)
      TyQual c t -> TyQual (go c) (go t)
      t -> t


-- | The type left after n arguments.
resultAfter :: Project -> Int -> Ty -> Maybe Ty
resultAfter p = go
  where
    go :: Int -> Ty -> Maybe Ty
    go n t = case t of
      TyForall _ u -> go n u
      TyQual _ u -> go n u
      _ | n == 0 -> Just t
      TyFun _ b -> go (n - 1) b
      TyCon {} -> let e = expand p t in if sameHead t e then Nothing else go n e
      _ -> Nothing
    sameHead a b = tyHead a == tyHead b


exprType :: Project -> Hie -> LHsExpr GhcPs -> Maybe Ty
exprType p hie = go
  where
    at l = case typesAt hie (posOf (locA l)) of
      t : _ -> Just t
      [] -> Nothing

    go (L l e) = case at l of
      -- several types are recorded at an overloaded literal, in any order: the one of `fromString` or `fromInteger` says
      -- which is the literal's
      Just _ | literal e, t : _ <- [ t | TyFun a t <- typesAt hie (posOf (locA l)), isStringTy p a || fmap nrOcc (tyHead a) `elem` [Just "Integer", Just "Rational", Just "Ratio"] ] -> Just t
      Just t -> Just t
      Nothing -> case e of
        HsVar _ n -> case identAt hie (posOf (locA n)) (occNameString (rdrNameOcc (unLoc n))) of
          Just i | Just t <- idTy i, monoTy t -> Just t
          _ -> Nothing
        HsApp _ f _ -> go f >>= resultAfter p 1
        HsAppType _ f _ -> go f
        HsPar _ x -> go x
        OpApp {} -> tree (opTree p hie (L l e))
        HsIf _ _ a b -> go a `orElse` go b
        HsLet _ _ b -> go b
        HsCase _ _ mg -> firstJust [ go b | L _ a <- unLoc (mg_alts mg), L _ (GRHS _ _ b) <- grhssGRHSs (m_grhss a) ]
        HsMultiIf _ gs -> firstJust [ go b | L _ (GRHS _ _ b) <- gs ]
        HsDo _ ListComp _ -> Nothing
        HsDo _ _ ss -> fst <$> doMonad p hie (unLoc ss)
        ExprWithTySig _ x _ -> go x
        _ -> Nothing

    -- the parser does not know yet that a string literal is overloaded
    literal = \case { HsOverLit {} -> True; HsLit {} -> True; _ -> False }

    tree = \case
      Leaf x -> go x
      NegTree x -> tree x
      Node a o b -> case opName o of
        -- the result of `f $ x` is also the result of `f`, when the operator has no type of its own
        Just s | s `elem` ["$", "$!"] -> (go o >>= resultAfter p 2) `orElse` (tree a >>= resultAfter p 1)
        Just "seq" -> tree b
        _ -> go o >>= resultAfter p 2


monoTy :: Ty -> Bool
monoTy = \case
  TyForall {} -> False
  TyQual {} -> False
  _ -> True


firstJust :: [Maybe a] -> Maybe a
firstJust = foldr orElse Nothing


orElse :: Maybe a -> Maybe a -> Maybe a
orElse a b = maybe b Just a


stmtType :: Project -> Hie -> ExprLStmt GhcPs -> Maybe Ty
stmtType p hie (L _ s) = case s of
  LastStmt _ b _ _ -> exprType p hie b
  BodyStmt _ b _ _ -> exprType p hie b
  BindStmt _ _ b -> exprType p hie b
  _ -> Nothing


data MonadSource = FromLast | FromStatement
  deriving (Eq, Show)


-- | The type of a `do` block: its last statement's type, or, when that is unknown, the type of another statement
-- (then only the monad is right, not the result type).
doMonad :: Project -> Hie -> [ExprLStmt GhcPs] -> Maybe (Ty, MonadSource)
doMonad p hie ss = case reverse ss of
  [] -> Nothing
  l : before -> case usable =<< stmtType p hie l of
    Just t -> Just (t, FromLast)
    Nothing -> fmap (\t -> (t, FromStatement)) (firstJust (map (\s -> usable =<< stmtType p hie s) before))
  where
    -- `TyVar m` applied is a monad too: a function generic in its monad
    usable t = case expand p t of
      e@(TyCon _ (_ : _)) -> Just e
      e@(TyApp (TyVar _) _) -> Just e
      _ -> Nothing


isListTy, isStringTy, isCharTy :: Project -> Ty -> Bool
isListTy p t = case expand p t of
  TyCon c _ -> nrOcc c `elem` ["List", "[]"] && fmap (take 4) (nrMod c) == Just "GHC."
  _ -> False
isStringTy p t = case expand p t of
  u@(TyCon _ [a]) -> isListTy p u && isCharTy p a
  _ -> False
isCharTy p t = case expand p t of
  TyCon c [] -> nrOcc c == "Char"
  _ -> False
