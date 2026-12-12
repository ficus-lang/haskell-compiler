{-# LANGUAGE LambdaCase #-}
-- | A whole module: header (R1), imports computed from the names used, declarations in source order with the comments
-- between them, and the subset that can be compiled while parts are unmapped.
module T5.Module (Output(..), translateModule, Request(..)) where

import Data.List (intercalate, isPrefixOf, nub, sort)
import qualified Data.Map.Strict as Map
import Data.Maybe (mapMaybe)
import qualified Data.Set as Set

import GHC.Hs hiding (Pat, comments)
import GHC.Types.Name.Occurrence (occNameString)
import GHC.Types.Name.Reader (rdrNameOcc)
import GHC.Types.SrcLoc

import T5.Fic
import T5.Front
import T5.Names
import T5.Print
import T5.Project
import T5.Translate


data Request = Request
  { rqSubset :: Bool              -- ^ leave out what is unmapped, and what needs it
  , rqAvailable :: Set.Set String -- ^ project modules (Ficus names) a subset may import
  }


data Output = Output
  { ouName :: String
  , ouText :: String
  , ouIssues :: [Issue]
  , ouDecls :: Int                          -- ^ declarations translated
  , ouDropped :: [(String, String)]         -- ^ subset only: what was left out, and why
  }


translateModule :: Cx -> Request -> Output
translateModule cx rq = Output
  { ouName = ficusName
  , ouText = unlines (concat [header, importLines, concat (zipWith declaration [0 :: Int ..] kept)])
  , ouIssues = Set.toAscList (Set.fromList (issuesOf emitted))
  , ouDecls = length emitted
  , ouDropped = dropped
  }
  where
    m = cxMod cx
    ficusName = Map.findWithDefault (hmName m) (hmName m) (cxModules cx)
    emitted = translateDecls cx

    (kept, dropped) | rqSubset rq = subset (rqAvailable rq) emitted
                    | otherwise = (emitted, [])

    names = Names
      { nmTops = Set.fromList [ n | e <- kept, TopFun n _ _ _ <- [emTop e] ]
      , nmTypes = Set.fromList (concat [ definedTypes (emTop e) | e <- kept ])
      }

    -- header
    defined = Set.union (nmTops names) (nmTypes names)
    header = case hsmodExports (hmAst m) of
      Nothing -> ["module " ++ ficusName ++ " exposing (..)"]
      Just (L _ ies) -> case [ x | Just (x, n) <- map (exported . unLoc) ies, not (rqSubset rq) || n `Set.member` defined ] of
        [] -> ["module " ++ ficusName ++ " exposing (..)"]
        xs -> ("module " ++ ficusName ++ " exposing") : [ "    " ++ s ++ " " ++ x | (s, x) <- zip ("(" : repeat ",") (nub xs) ] ++ ["    )"]
    exported = \case
      IEVar _ n _ | isField (occW n) -> Nothing
                  | otherwise -> let t = topName (cxProj cx) (hmName m) (occW n) in Just (t, t)
      IEThingAbs _ n _ -> Just (typeExport False n)
      IEThingAll _ n _ -> Just (typeExport True n)
      IEThingWith _ n _ _ _ -> Just (typeExport True n)
      _ -> Nothing
    occW = occNameString . rdrNameOcc . ieWrappedName . unLoc
    isField f = Map.member (hmName m, f) (prFields (cxProj cx))
    typeExport open n =
      let q = (hmName m, occW n)
          t = case rowsFor (cxTable cx) "type" (NameRef (Just (fst q)) (snd q) 0) of { r : _ -> snd (rowFicus r); [] -> mangle (snd q) }
          alias = maybe True tiAlias (Map.lookup q (prTypes (cxProj cx)))
      in (if open && not alias then t ++ "(..)" else t, t)

    -- imports
    refs = Set.unions (map (refsOf . emTop) kept)
    importLines = case concatMap importLine homes of
      [] -> []
      ls -> "" : "" : ls
    homes = sort (nub [ refHome r | r <- Set.toList refs, refHome r /= "" ])
    importLine h =
      let mine = [ r | r <- Set.toList refs, refHome r == h ]
          quals = nub (mapMaybe refQual mine)
          exposed = sort (nub [ exposeText r | r <- mine, refQual r == Nothing ])
          exposing = if null exposed then "" else " exposing (" ++ intercalate ", " exposed ++ ")"
      in if h `Set.member` defaultModules then [] else case quals of
        [] -> ["import " ++ h ++ exposing]
        q : qs -> ("import " ++ h ++ (if importAlias q == h then "" else " as " ++ importAlias q) ++ exposing)
                    : [ "import " ++ h ++ " as " ++ importAlias q' | q' <- qs ]
    -- a constructor is exposed through its type
    exposeText r
      | isConName (refName r) = case [ snd t | (t, ti) <- Map.toList (prTypes (cxProj cx)), Map.lookup (fst t) (cxModules cx) == Just (refHome r), c <- tiCons ti, ciName c == refName r, not (tiAlias ti) ] of
          t : _ -> t ++ "(..)"
          [] -> refName r
      | otherwise = refName r

    -- declarations
    ordered = zip kept ((0, 0) : [ endOf e | e <- kept ])
    endOf e = let (_, _, l, c) = emPos e in (l, c)
    declaration i e =
      let after = if i == 0 then importEnd else fst (snd (ordered !! i))
          (start, _, _, _) = emPos e
          (cs, attached) = comments (slice after start)
      in case cs of
        [] -> "" : "" : body
        _ | attached -> "" : "" : "" : cs ++ body
          | otherwise -> "" : "" : "" : cs ++ ["", ""] ++ body
      where body = printTop names (renameAliases (emTop e))
    importEnd = maximum (headerEnd : [ l | L s _ <- hsmodImports (hmAst m), let (_, _, l, _) = posOf (locA s) ])
    headerEnd = case hsmodExports (hmAst m) of
      Just (L s _) -> let (_, _, l, _) = posOf (locA s) in l
      Nothing -> 1
    slice a b = take (b - a - 1) (drop a (hmSource m))


-- | The comment lines at the margin between two declarations, and whether they touch the next one.
comments :: [String] -> ([String], Bool)
comments ls = (trim (collapse [ l | l <- ls, keep l ]), touching)
  where
    keep l = null l || "--" `isPrefixOf` l
    touching = case reverse (dropWhile (== "where") ls) of { l : _ -> "--" `isPrefixOf` l; [] -> False }
    trim = dropWhile null . reverse . dropWhile null . reverse
    collapse = \case
      "" : "" : "" : xs -> collapse ("" : "" : xs)
      x : xs -> x : collapse xs
      [] -> []


-- | Import aliases that would shadow a default import are renamed at every use too.
renameAliases :: Top -> Top
renameAliases = mapRefs (\r -> if refHome r `Set.member` defaultModules then r else r { refQual = fmap importAlias (refQual r) })


definedTypes :: Top -> [String]
definedTypes = \case
  TopType n _ cs _ _ -> n : map fst cs
  TopAlias n _ _ -> [n]
  _ -> []


definedNames :: Top -> [String]
definedNames = \case
  TopFun n _ _ _ -> [n]
  t -> definedTypes t



-- THE SUBSET


-- | Leave out declarations with holes, declarations that need a module that is not there, and, until nothing changes,
-- declarations that need one that was left out.
subset :: Set.Set String -> [Emitted] -> ([Emitted], [(String, String)])
subset available es = go firstKeep firstDrop
  where
    firstDrop = [ (label e, why) | e <- es, Just why <- [reason e] ]
    firstKeep = [ e | e <- es, Nothing <- [reason e] ]
    reason e = case ([ i | i <- topHoles (emTop e) ], [ h | r <- Set.toList (refsOf (emTop e)), let h = refHome r, missing h ]) of
      (i : _, _) -> Just (isRule i ++ " " ++ isWhat i)
      (_, h : _) -> Just ("needs " ++ h)
      _ -> Nothing
    missing h = not (h == "" || h `Set.member` defaultModules || h `Set.member` available)
    label e = case emTop e of
      TopFun n _ _ _ -> n
      TopType n _ _ _ _ -> n
      TopAlias n _ _ -> n
      TopHole i -> isWhat i
    go keep dropped =
      let here = Set.fromList (concatMap (definedNames . emTop) keep)
          all' = Set.fromList (concatMap (definedNames . emTop) es)
          lost e = [ refName r | r <- Set.toList (refsOf (emTop e)), refHome r == "", refName r `Set.member` all', not (refName r `Set.member` here) ]
          (bad, good) = (filter (not . null . lost) keep, filter (null . lost) keep)
      in if null bad then (keep, dropped) else go good (dropped ++ [ (label e, "needs " ++ unwords (take 1 (lost e))) | e <- bad ])


topHoles :: Top -> [Issue]
topHoles = \case
  TopHole i -> [i]
  TopFun _ t ps b -> maybe [] typeHoles t ++ concatMap patHoles ps ++ expHoles b
  TopAlias _ _ t -> typeHoles t
  TopType _ _ cs _ ms -> concatMap typeHoles (concatMap snd cs) ++ concat [ typeHoles t ++ concatMap patHoles ps ++ expHoles b | Member _ t ps b <- ms ]


typeHoles :: Typ -> [Issue]
typeHoles = \case
  THole i -> [i]
  TCon _ as -> concatMap typeHoles as
  TFun a b -> typeHoles a ++ typeHoles b
  TTup as -> concatMap typeHoles as
  TRec fs -> concatMap (typeHoles . snd) fs
  TVar _ -> []


patHoles :: Pat -> [Issue]
patHoles = \case
  PHole i -> [i]
  PCon _ ps -> concatMap patHoles ps
  PTup ps -> concatMap patHoles ps
  PLst ps -> concatMap patHoles ps
  PCons a b -> patHoles a ++ patHoles b
  PAs p _ -> patHoles p
  _ -> []


expHoles :: Exp -> [Issue]
expHoles e = concat [ here x | x <- universe e ]
  where
    here = \case
      Hole i -> [i]
      Lam ps _ -> concatMap patHoles ps
      Case _ as -> concatMap (patHoles . fst) as
      Let ds _ -> concat [ case d of { Fun _ t ps _ -> maybe [] typeHoles t ++ concatMap patHoles ps; Destr p _ -> patHoles p } | d <- ds ]
      _ -> []



-- REFERENCES


refsOf :: Top -> Set.Set Ref
refsOf t = Set.fromList (collect t)


collect :: Top -> [Ref]
collect = \case
  TopHole _ -> []
  TopFun _ t ps b -> maybe [] typeRefs t ++ concatMap patRefs ps ++ expRefs b
  TopAlias _ _ t -> typeRefs t
  TopType _ _ cs _ ms -> concatMap typeRefs (concatMap snd cs) ++ concat [ typeRefs t ++ concatMap patRefs ps ++ expRefs b | Member _ t ps b <- ms ]


typeRefs :: Typ -> [Ref]
typeRefs = \case
  TCon r as -> r : concatMap typeRefs as
  TFun a b -> typeRefs a ++ typeRefs b
  TTup as -> concatMap typeRefs as
  TRec fs -> concatMap (typeRefs . snd) fs
  _ -> []


patRefs :: Pat -> [Ref]
patRefs = \case
  PCon r ps -> r : concatMap patRefs ps
  PTup ps -> concatMap patRefs ps
  PLst ps -> concatMap patRefs ps
  PCons a b -> patRefs a ++ patRefs b
  PAs p _ -> patRefs p
  _ -> []


expRefs :: Exp -> [Ref]
expRefs e = concat [ here x | x <- universe e ]
  where
    here = \case
      Var r -> [r]
      Lam ps _ -> concatMap patRefs ps
      Case _ as -> concatMap (patRefs . fst) as
      Let ds _ -> concat [ case d of { Fun _ t ps _ -> maybe [] typeRefs t ++ concatMap patRefs ps; Destr p _ -> patRefs p } | d <- ds ]
      _ -> []


mapRefs :: (Ref -> Ref) -> Top -> Top
mapRefs f = \case
  TopFun n t ps b -> TopFun n (fmap ty t) (map pa ps) (ex b)
  TopAlias n vs t -> TopAlias n vs (ty t)
  TopType n vs cs ds ms -> TopType n vs [ (c, map ty ts) | (c, ts) <- cs ] ds [ Member k (ty t) (map pa ps) (ex b) | Member k t ps b <- ms ]
  t -> t
  where
    ty = \case
      TCon r as -> TCon (f r) (map ty as)
      TFun a b -> TFun (ty a) (ty b)
      TTup as -> TTup (map ty as)
      TRec fs -> TRec [ (n, ty t) | (n, t) <- fs ]
      t -> t
    pa = \case
      PCon r ps -> PCon (f r) (map pa ps)
      PTup ps -> PTup (map pa ps)
      PLst ps -> PLst (map pa ps)
      PCons a b -> PCons (pa a) (pa b)
      PAs p l -> PAs (pa p) l
      p -> p
    ex = \case
      Var r -> Var (f r)
      Lam ps b -> Lam (map pa ps) (ex b)
      Case s as -> Case (ex s) [ (pa p, ex b) | (p, b) <- as ]
      Let ds b -> Let [ case d of { Fun l t ps e -> Fun l (fmap ty t) (map pa ps) (ex e); Destr p e -> Destr (pa p) (ex e) } | d <- ds ] (ex b)
      e -> mapE ex e
