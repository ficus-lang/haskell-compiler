{-# LANGUAGE LambdaCase #-}
-- | A whole module: header (R1), imports computed from the names used, declarations in source order with the comments
-- between them, and the subset that can be compiled while parts are unmapped.
module T5.Module (Output(..), translateModule, Request(..), allDefined, jointSubset, refsOf, fullyMapped, assume) where

import Data.List (intercalate, isPrefixOf, nub, sort)
import qualified Data.Map.Strict as Map
import Data.Maybe (mapMaybe)
import qualified Data.Set as Set

import GHC.Hs hiding (Pat, PatSyn, comments)
import qualified GHC.Hs as Hs
import GHC.Types.Name.Occurrence (occNameString)
import GHC.Types.Name.Reader (rdrNameOcc)
import GHC.Types.SrcLoc

import T5.Fmn
import T5.Front
import T5.Generic
import T5.Names
import T5.Print
import T5.Project
import T5.Translate


data Request = Request
  { rqSubset :: Bool              -- ^ leave out what is unmapped, and what needs it
  , rqAvailable :: Map.Map String (Maybe (Set.Set Entity))
      -- ^ modules (Firmiana names) a subset may import, with the names they define; Nothing: every name (hand written)
  }


data Output = Output
  { ouName :: String
  , ouText :: String
  , ouIssues :: [Issue]
  , ouDecls :: Int                          -- ^ declarations translated
  , ouDefined :: Set.Set Entity             -- ^ what the declarations in the text define
  , ouDropped :: [(String, String)]         -- ^ subset only: what was left out, and why
  }


-- | The names a module defines when nothing is left out.
allDefined :: [Emitted] -> Set.Set Entity
allDefined = Set.fromList . concatMap (definedNames . emTop)


-- | Subsets of several modules that only use what the others still define: repeated until nothing more is lost.
jointSubset :: Map.Map String (Maybe (Set.Set Entity)) -> [(Cx, [Emitted])] -> [Output]
jointSubset lib ms = go (Map.fromList [ (nameOf cx, allDefined es) | (cx, es) <- ms ])
  where
    nameOf cx = Map.findWithDefault "" (hmName (cxMod cx)) (cxModules cx)
    go known =
      let outs = [ translateModule cx es (Request True (Map.union lib (Map.map Just known))) | (cx, es) <- ms ]
          known' = Map.fromList [ (ouName o, ouDefined o) | o <- outs ]
      in if known' == known then outs else go known'


translateModule :: Cx -> [Emitted] -> Request -> Output
translateModule cx emitted rq = Output
  { ouName = firmianaName
  , ouText = unlines (concat [header, importLines, concat (zipWith declaration [0 :: Int ..] kept), nothing])
  , ouIssues = Set.toAscList (Set.fromList (issuesOf emitted))
  , ouDecls = length emitted
  , ouDefined = Set.fromList (concatMap (definedNames . emTop) kept)
  , ouDropped = dropped
  }
  where
    m = cxMod cx
    firmianaName = Map.findWithDefault (hmName m) (hmName m) (cxModules cx)

    (selected, dropped) | rqSubset rq = subset (rqAvailable rq) emitted
                        | otherwise = (emitted, [])
    kept = [ e { emTop = mapRefs unambiguous (emTop e) } | e <- selected ]

    -- Haskell may import one function of a module under the alias of another module; Firmiana imports whole modules, so that a
    -- name that both have needs its module's full name
    unambiguous r
      | Just q <- refQual r, any (\h -> h /= refHome r && refName r `Set.member` namesOf h) (Map.findWithDefault [] q aliased) = r { refQual = Just (refHome r) }
      -- a name that the source does not write takes the alias that the module is imported under for other names
      | refQual r == Just (refHome r), q : _ <- [ q | (q, [h]) <- Map.toList aliased, h == refHome r, q /= h ] = r { refQual = Just q }
      | otherwise = r
    aliased = Map.map nub (Map.fromListWith (++) [ (q, [refHome r]) | e <- selected, r <- Set.toList (refsOf (emTop e)), Just q <- [refQual r] ])
    namesOf h = Map.findWithDefault Set.empty h owned
    owned = Map.fromList [ (h, Set.union (Set.map (topName (cxProj cx) h') names') (Set.fromList [ n | (m', n) <- Map.keys (prTypes (cxProj cx)) ++ Map.keys (prCons (cxProj cx)), m' == h' ]))
                         | (h', h) <- Map.toList (cxModules cx), length (filter (h `elem`) (Map.elems aliased)) > 0, Just names' <- [Map.lookup h' (prTops (cxProj cx))] ]

    -- Firmiana does not accept a module without declarations (one that only exports other modules, for example)
    nothing = if null kept then ["", "", "noDeclarations : ()", "noDeclarations =", "    ()"] else []

    names = Names
      { nmTops = Set.fromList [ n | e <- kept, TopFun n _ _ _ <- [emTop e] ]
      , nmTypes = Set.fromList (concat [ definedTypes (emTop e) | e <- kept ])
      }

    -- header
    defined = Set.union (nmTops names) (nmTypes names)
    header = case hsmodExports (hmAst m) of
      Nothing -> ["module " ++ firmianaName ++ " exposing (..)"]
      Just (L _ ies) -> case [ x | Just (x, n) <- map (exported . unLoc) ies, not (rqSubset rq) || n `Set.member` defined ] of
        [] -> ["module " ++ firmianaName ++ " exposing (..)"]
        ys | xs <- ys ++ implicit -> ("module " ++ firmianaName ++ " exposing") : [ "    " ++ s ++ " " ++ x | (s, x) <- zip ("(" : repeat ",") (nub xs) ] ++ ["    )"]
    -- R25: what instances became; Haskell exports instances without a word
    implicit = [ n | e <- kept, emImplicit e, TopFun n _ _ _ <- [emTop e] ]
    exported = \case
      IEVar _ n _ | Map.member (hmName m, occW n) (prPatSyns (cxProj cx)) -> Nothing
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
          t = case rowsFor (cxTable cx) "type" (NameRef (Just (fst q)) (snd q) 0) of { r : _ -> snd (rowFirmiana r); [] -> mangle (snd q) }
          alias = maybe True tiAlias (Map.lookup q (prTypes (cxProj cx)))
          -- the users of a pattern synonym see the constructors behind it
          behind = or [ ciName c `elem` conNames p | p <- Map.elems (prPatSyns (cxProj cx)), hmName (psMod p) == hmName m, Just ti <- [Map.lookup q (prTypes (cxProj cx))], c <- tiCons ti ]
      in (if (open || behind) && not alias then t ++ "(..)" else t, t)

    conNames p = [ occNameString (rdrNameOcc (unLoc c)) | ConPat { pat_con = c } <- foldTree (on (\(x :: Hs.Pat GhcPs) -> [x])) (psPat p) ]

    -- imports
    refs = Set.unions (map (refsOf . emTop) kept)
    importLines = case concatMap importLine homes of
      [] -> []
      ls -> "" : "" : ls
    homes = sort (nub [ refHome r | r <- Set.toList refs, refHome r /= "" ])
    importLine h =
      let mine = [ r | r <- Set.toList refs, refHome r == h ]
          quals = nub (mapMaybe refQual mine)
          -- a type and a constructor of another type may have the same name
          open = nub ([ refName r | r <- mine, refQual r == Nothing, r `Set.member` typeRefs ] ++ [ constructorText r | r <- mine, refQual r == Nothing, r `Set.member` valueRefs ])
          exposed = sort [ x | x <- open, (x ++ "(..)") `notElem` open ]
          exposing = if null exposed then "" else " exposing (" ++ intercalate ", " exposed ++ ")"
      in if h `Set.member` defaultModules then [] else case quals of
        [] -> ["import " ++ h ++ exposing]
        q : qs -> ("import " ++ h ++ (if importAlias q == h then "" else " as " ++ importAlias q) ++ exposing)
                    : [ "import " ++ h ++ " as " ++ importAlias q' | q' <- qs ]
    (typeRefs, valueRefs) = (Set.fromList (concatMap (fst . collect . emTop) kept), Set.fromList (concatMap (snd . collect . emTop) kept))
    -- a constructor is exposed through its type
    constructorText r
      | isConName (refName r) = case [ typeName cx t | (t, ti) <- Map.toList (prTypes (cxProj cx)), Map.lookup (fst t) (cxModules cx) == Just (refHome r), c <- tiCons ti, ciName c == refName r, not (tiAlias ti) ] of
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
    -- the line after the last comment line: a signature, or the declaration itself
    touching = case break ("--" `isPrefixOf`) (reverse ls) of
      (after, _ : _) -> null after || not (null (last after))
      _ -> False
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


-- | Types and values (with constructors) are separate namespaces.
data Space = TypeSpace | ValueSpace
  deriving (Eq, Ord, Show)

type Entity = (Space, String)


definedNames :: Top -> [Entity]
definedNames = \case
  TopFun n _ _ _ -> [(ValueSpace, n)]
  TopType n _ cs _ _ -> (TypeSpace, n) : [ (ValueSpace, c) | (c, _) <- cs ]
  TopAlias n _ t -> (TypeSpace, n) : [ (ValueSpace, n) | TRec _ <- [t] ]
  TopHole _ -> []


-- | What a declaration refers to, by home module.
needsOf :: Top -> Set.Set (String, Entity)
needsOf t = Set.fromList ([ (refHome r, (TypeSpace, refName r)) | r <- fst (collect t) ] ++ [ (refHome r, (ValueSpace, refName r)) | r <- snd (collect t) ])



-- THE SUBSET


-- | Leave out declarations with holes, declarations that need a module that is not there, and, until nothing changes,
-- declarations that need one that was left out.
subset :: Map.Map String (Maybe (Set.Set Entity)) -> [Emitted] -> ([Emitted], [(String, String)])
subset available es = go firstKeep firstDrop
  where
    firstDrop = [ (label e, why) | e <- es, Just why <- [reason e] ]
    firstKeep = [ e | e <- es, Nothing <- [reason e] ]
    reason e = case ([ i | i <- topHoles (emTop e) ], [ if known h then h ++ "." ++ snd n else h | (h, n) <- Set.toList (needsOf (emTop e)), missing h n ]) of
      (i : _, _) -> Just (isRule i ++ " " ++ isWhat i)
      (_, h : _) -> Just ("needs " ++ h)
      _ -> Nothing
    known h = Map.member h available
    missing h n
      | h == "" || h `Set.member` defaultModules || h `Set.member` overlayModules = False
      | otherwise = case Map.lookup h available of
          Nothing -> True
          Just Nothing -> False
          Just (Just ns) -> not (n `Set.member` ns)
    label e = case emTop e of
      TopFun n _ _ _ -> n
      TopType n _ _ _ _ -> n
      TopAlias n _ _ -> n
      TopHole i -> isWhat i
    go keep dropped =
      let here = Set.fromList (concatMap (definedNames . emTop) keep)
          lost e = [ snd n | ("", n) <- Set.toList (needsOf (emTop e)), not (n `Set.member` here) ]
          (bad, good) = (filter (not . null . lost) keep, filter (null . lost) keep)
      in if null bad then (keep, dropped) else go good (dropped ++ [ (label e, "needs " ++ unwords (take 1 (lost e))) | e <- bad ])


fullyMapped :: Top -> Bool
fullyMapped = null . topHoles


-- | For checking only: what is not mapped exists, without a body, and a library type without a rule is one opaque type.
-- Declarations that use them can then be compiled.
assume :: Emitted -> Emitted
assume e = case filled (emTop e) of
  TopAlias n vs t | any (`notElem` typeVars t) vs -> e { emTop = TopType n vs [(n ++ "Assumed", [])] ["compare"] [] }
  TopFun n (Just t) _ b | null (typeHoles t), not (null (topHoles (emTop e))), not (null (expHoles b)) || not (null (topHoles (filled (emTop e)))) ->
    e { emTop = TopFun n (Just t) [] (App (Var (Ref "T5Assumed" (Just "T5Assumed") "value")) [Tup []]) }
  -- a written `compare` is not looked at here: it may need a kernel
  TopType n vs cs derived ms
    | null (concatMap typeHoles (concatMap snd cs)) -> e { emTop = TopType n vs cs derived [ Member k t [PWild, PWild] (App (Var (Ref "T5Assumed" (Just "T5Assumed") "value")) [Tup []]) | Member k t _ _ <- ms ] }
    | otherwise -> e { emTop = TopType n vs [(n ++ "Assumed", [])] ["compare"] [] }
  t -> e { emTop = t }
  where
    filled = \case
      TopFun n t ps b -> TopFun n (fmap fill t) ps b
      TopType n vs cs derived ms -> TopType n vs [ (c, map fill ts) | (c, ts) <- cs ] derived ms
      TopAlias n vs t -> TopAlias n vs (fill t)
      t -> t
    fill = \case
      THole i | isRule i /= "R18" -> TCon (Ref "T5Assumed" (Just "T5Assumed") "Opaque") []
      TCon c ts -> TCon c (map fill ts)
      TFun a b -> TFun (fill a) (fill b)
      TTup ts -> TTup (map fill ts)
      TRec fs -> TRec [ (f, fill t) | (f, t) <- fs ]
      t -> t


typeVars :: Typ -> [String]
typeVars = \case
  TVar v -> [v]
  TCon _ ts -> concatMap typeVars ts
  TFun a b -> typeVars a ++ typeVars b
  TTup ts -> concatMap typeVars ts
  TRec fs -> concatMap (typeVars . snd) fs
  THole _ -> []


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
      Bind _ _ p _ -> patHoles p
      Case _ as -> concatMap (patHoles . fst) as
      Let ds _ -> concat [ case d of { Fun _ t ps _ -> maybe [] typeHoles t ++ concatMap patHoles ps; Destr p _ -> patHoles p } | d <- ds ]
      _ -> []



-- REFERENCES


refsOf :: Top -> Set.Set Ref
refsOf t = let (ts, vs) = collect t in Set.fromList (ts ++ vs)


-- | References to types, and to values and constructors.
collect :: Top -> ([Ref], [Ref])
collect = \case
  TopHole _ -> ([], [])
  TopFun _ t ps b -> function t ps b
  TopAlias _ _ t -> (typeRefs t, [])
  TopType _ _ cs _ ms -> mconcat ((concatMap typeRefs (concatMap snd cs), []) : [ function (Just t) ps b | Member _ t ps b <- ms ])
  where
    function t ps b = (maybe [] typeRefs t, concatMap patRefs ps) <> expRefs b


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


expRefs :: Exp -> ([Ref], [Ref])
expRefs e = mconcat [ here x | x <- universe e ]
  where
    here = \case
      Var r -> ([], [r])
      Lam ps _ -> ([], concatMap patRefs ps)
      Bind _ _ p _ -> ([], patRefs p)
      Case _ as -> ([], concatMap (patRefs . fst) as)
      Let ds _ -> mconcat [ case d of { Fun _ t ps _ -> (maybe [] typeRefs t, concatMap patRefs ps); Destr p _ -> ([], patRefs p) } | d <- ds ]
      _ -> ([], [])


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
      Bind c m p b -> Bind (ex c) (ex m) (pa p) (ex b)
      Case s as -> Case (ex s) [ (pa p, ex b) | (p, b) <- as ]
      Let ds b -> Let [ case d of { Fun l t ps e -> Fun l (fmap ty t) (map pa ps) (ex e); Destr p e -> Destr (pa p) (ex e) } | d <- ds ] (ex b)
      e -> mapE ex e
