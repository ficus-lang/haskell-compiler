{-# LANGUAGE LambdaCase #-}
-- | What Firmiana computes when a constructor, a record, a tuple or a list is built, or a function is called that no one knows, and
-- Haskell only when the field, the element or the parameter is used: counted, not changed. R28 (T5.Delay) cannot delay it: the type
-- of the field would be another one.
--
-- Listed is what may crash or calls itself again (T5.Lazy's classes), in the holder itself or in a local value or parameter that
-- nothing but a holder uses for certain.
module T5.Held (Held(..), heldValues) where

import qualified Data.Map.Strict as Map
import qualified Data.Set as Set

import T5.Fmn
import T5.Lazy


data Held = Held
  { heKind :: String          -- ^ field, record, tuple, element, matched tuple, function value, library
  , heHolder :: String
  , heCost :: Cost
  , heThrough :: String       -- ^ the local value or parameter that has the work, or ""
  , hePart :: Bool            -- ^ a recursion of which every call gets a part of what this function has taken apart
  , heModule :: String
  , heLine :: Int
  , heFunction :: String
  , heText :: String
  }


heldValues :: Analysis -> [Fn] -> [Held]
heldValues an fns = concatMap ofFn fns
  where
    unsafe = \case { Just c | coClass c /= "work" -> Just c; _ -> Nothing }

    -- local values and parameters with such work, that a holder alone may use
    risky = more (Map.fromList
      ([ ((m, locId v), (locBase v, c, partial m b e)) | f <- fns, let m = fnModule f, (around, Let ds s, b) <- walk m [G m (fnName f)] (fnBody f), d <- ds, isValue d, let e = decBody d
         , Just c <- [unsafe (anCost an m around e)], let used = closed m ds (must NotHeld (anHeld an) m s), not (any (used `has`) (decVars d)), v <- decVars d ]
       ++ [ ((home k, locId v), (locBase v, c, partial m b a)) | (m, around, b, k, i, a) <- passed, Just c <- [unsafe (anCost an m around a)], Just v <- [loose k i] ]))
    more known =
      let new = Map.fromList
            ([ ((m, locId v), r) | f <- fns, let m = fnModule f, (_, Let ds s, _) <- walk m [] (fnBody f), d <- ds, isValue d, Just r <- [through known m (decBody d)]
               , let used = closed m ds (must NotHeld (anHeld an) m s), not (any (used `has`) (decVars d)), v <- decVars d ]
             ++ [ ((home k, locId v), r) | (m, _, _, k, i, a) <- passed, Just r <- [through known m a], Just v <- [loose k i] ])
          known' = Map.union known new
      in if Map.size known' == Map.size known then known else more known'
    through known m e = case [ r | l <- Set.toList (eagerLocals e), Just r <- [Map.lookup (m, l) known] ] of { r : _ -> Just r; [] -> Nothing }
    home = \case { G h _ -> h; L h _ -> h }
    -- the variable of a parameter that the function does not use for certain
    loose k i = case (Map.lookup k (anDefined an), Map.lookup k (anHeld an)) of
      (Just (ps, _), Just used) | PVar v : _ <- drop i ps, False : _ <- drop i used -> Just v
      _ -> Nothing
    passed = [ (m, around, b, k, i, a) | f <- fns, let m = fnModule f, (around, e, b) <- walk m [G m (fnName f)] (fnBody f), (h, as@(_ : _)) <- [unApp e], Just k <- [keyOf m h], Map.member k (anHeld an), (i, a) <- zip [0 ..] as ]
    closed m ds s =
      let s' = foldr (\d u -> join u (must NotHeld (anHeld an) m (decBody d))) s [ d | d <- ds, any (s `has`) (decVars d) ]
      in if all (\v -> has s v == has s' v) (concatMap decVars ds) then s' else closed m ds s'
    isValue = \case { Fun _ _ [] (Lam _ _) -> False; Fun _ _ (_ : _) _ -> False; _ -> True }

    ofFn f =
      [ Held kind holder c name part m (fnLine f) (fnName f) (anText an a)
      | (around, e, b) <- walk m [G m (fnName f)] (fnBody f), (kind, holder, as) <- holders m e, a <- as
      , (name, c, part) <- case unsafe (anCost an m around a) of
          Just c -> [("", c, partial m b a)]
          Nothing -> [ r | Just r <- [through risky m a] ] ]
      where m = fnModule f

    holders m e = case e of
      Tup as@(_ : _) -> [("tuple", "", as)]
      Lst as@(_ : _) -> [("element", "", as)]
      Bin "::" a b -> [("element", "::", [a, b])]
      Rec fs -> [ ("record", n, [a]) | (n, a) <- fs ]
      Upd _ fs -> [ ("record", n, [a]) | (n, a) <- fs ]
      _ -> case unApp e of
        (Var r, as@(_ : _)) | isConName (refName r) -> [("field", refName r, as)]
                            | Just k <- keyOf m (Var r), Map.member k (anDefined an) -> []
                            | otherwise -> [("library", maybe (refName r) (const (refHome r ++ "." ++ refName r)) (Just ()), as)]
        (Local l, as@(_ : _)) | Map.notMember (L m (locId l)) (anDefined an) -> [("function value", locBase l, as)]
        (Get _ n, as@(_ : _)) -> [("function value", "." ++ n, as)]
        _ -> []

    -- every expression, with the functions around it and the outermost body
    walk m around0 body = go around0 body
      where
        go around e = (around, e, body) : case e of
          Let ds b -> concat [ go (case d of { Fun l _ _ _ -> L m (locId l) : around; _ -> around }) (decBody d) | d <- ds ] ++ go around b
          -- an application is one node, with all its arguments
          _ -> case unApp e of
            (h, as@(_ : _)) -> concatMap (go around) (children h ++ as)
            _ -> concatMap (go around) (children e)

    -- all calls of a cycle in the expression get a part of something that was taken apart
    partial m body e =
      let parts = Set.fromList (concat [ concatMap (inside . fst) as | Case _ as <- universe body ] ++ concat [ inside p | Let ds _ <- universe body, Destr p _ <- ds ]
                                ++ concat [ concatMap under ps | x <- universe body, (Var r, as) <- [unApp x], refHome r `elem` ["List", "T5.Map", "T5.Set", "Maybe", "T5.List"], Lam ps _ <- as ])
          calls = [ as | (c, h) <- eagerCalls e, Just k <- [keyOf m h], Just _ <- [anCycle an k], let (_, as) = unApp c ]
      in not (null calls) && all (any (\a -> not (Set.null (Set.map locId (locals a) `Set.intersection` parts)))) calls
    -- variables below a constructor; all variables
    inside = \case { PCon _ ps -> concatMap under ps; PTup ps -> concatMap inside ps; PVar _ -> []; p -> under p }
    under p = [ locId v | v <- patVars p ]


