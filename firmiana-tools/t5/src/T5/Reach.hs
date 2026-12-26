{-# LANGUAGE LambdaCase #-}
-- | Which top level declarations a declaration needs, directly or not: every project name that the HIE file has inside it. Used to
-- tell what `make` needs from what only other commands need. An instance belongs to its type.
module T5.Reach (Decls, declsOf, declAt, reachable, instancesOf) where

import Data.List (sortOn)
import Data.Maybe (listToMaybe, mapMaybe)
import qualified Data.Map.Strict as Map
import qualified Data.Set as Set

import GHC.Hs
import GHC.Types.Name.Occurrence (occNameString)
import GHC.Types.Name.Reader (RdrName, rdrNameOcc)
import GHC.Types.SrcLoc

import T5.Front
import T5.Project
import T5.Types


-- | (first line, last line, the names it defines, the type and class names of an instance's head)
type Decls = [(Int, Int, [String], [QName])]


declsOf :: HMod -> Decls
declsOf m = sortOn (\(a, _, _, _) -> a) (mapMaybe one (hsmodDecls (hmAst m)))
  where
    occ :: RdrName -> String
    occ = occNameString . rdrNameOcc
    span' l = let (a, _, b, _) = posOf (locA l) in (a, b)
    one (L l d) = let (a, b) = span' l in case d of
      ValD _ FunBind { fun_id = n } -> Just (a, b, [occ (unLoc n)], [])
      ValD _ PatBind {} -> Just (a, b, definedIn a b, [])
      SigD _ (TypeSig _ ns _) -> Just (a, b, map (occ . unLoc) ns, [])
      SigD _ _ -> Nothing
      TyClD _ ClassDecl {} -> Just (a, b, definedIn a b, [])
      TyClD _ _ -> Just (a, b, definedIn a b, [])
      InstD _ _ -> Just (a, b, [], headNames a b)
      DerivD _ _ -> Just (a, b, [], headNames a b)
      ForD _ _ -> Just (a, b, definedIn a b, [])
      _ -> Nothing
    tops = [ (p, nrOcc (idName i)) | (p, is) <- Map.toList (hieIds (hmHie m)), i <- is, nrMod (idName i) == Just (hmName m) ]
    -- constructors and fields too: every own name in the span (a use of another own name only adds an edge that is there anyway)
    definedIn a b = Set.toList (Set.fromList [ n | ((l, _, _, _), n) <- tops, l >= a, l <= b, n `Set.member` declared a b ])
    declared a b = Set.fromList (concat [ names d | L l d <- hsmodDecls (hmAst m), span' l == (a, b) ])
    names = \case
      TyClD _ t -> case t of
        FamDecl {} -> []
        SynDecl { tcdLName = n } -> [occ (unLoc n)]
        DataDecl { tcdLName = n, tcdDataDefn = dd } -> occ (unLoc n) : concatMap (conNames . unLoc) (toCons (dd_cons dd))
        ClassDecl { tcdLName = n, tcdSigs = ss } -> occ (unLoc n) : concat [ map (occ . unLoc) ns | L _ (ClassOpSig _ _ ns _) <- ss ]
      ForD _ f -> [occ (unLoc (fd_name f))]
      ValD _ PatBind { pat_lhs = p } -> [ n | (q, n) <- tops, inside q (posOf (locA p)) ]
      _ -> []
    inside (a, b, c, d) (a', b', c', d') = (a, b) >= (a', b') && (c, d) <= (c', d')
    toCons = \case { NewTypeCon c -> [c]; DataTypeCons _ cs -> cs }
    conNames = \case
      ConDeclGADT { con_names = ns } -> foldr ((:) . occ . unLoc) [] ns
      ConDeclH98 { con_name = n, con_args = as } -> occ (unLoc n) : case as of
        RecCon (L _ fs) -> [ occ (unLoc (foLabel f)) | L _ cf <- fs, L _ f <- cd_fld_names cf ]
        _ -> []
    headNames a b = [ q | (l@(x, _, _, _), is) <- Map.toList (hieIds (hmHie m)), x == a, x <= b, l >= (a, 0, 0, 0), i <- is, Just q <- [qname (idName i)] ]


-- | the first name of the declaration at a line
declAt :: Decls -> Int -> Maybe String
declAt ds l = listToMaybe [ case ns of { n : _ -> n; [] -> "instance " ++ unwords (map snd hs) } | (a, b, ns, hs) <- ds, l >= a, l <= b ]


instancesOf :: Decls -> [(Int, Int, [QName])]
instancesOf ds = [ (a, b, hs) | (a, b, [], hs) <- ds ]


-- | All names needed from the roots; names of modules in `cut` are reached but not followed.
reachable :: (String -> Bool) -> [(HMod, Decls)] -> [QName] -> Set.Set QName
reachable cut mods = go Set.empty
  where
    go seen = \case
      [] -> seen
      q : qs | Set.member q seen -> go seen qs
             | cut (fst q) -> go (Set.insert q seen) qs
             | otherwise -> go (Set.insert q seen) (Map.findWithDefault [] q edges ++ qs)
    edges = Map.fromListWith (++)
      [ (from, to)
      | (m, ds) <- mods, (a, b, ns, hs) <- ds
      , let to = [ q | (_, is) <- Map.toList (lines' a b (hieIds (hmHie m))), i <- is, Just q <- [qname (idName i)], Set.member (fst q) project ] ++ map ((,) (hmName m)) ns
      , from <- if null ns then filter ((`Set.member` project) . fst) hs else map ((,) (hmName m)) ns ]
    project = Set.fromList (map (hmName . fst) mods)
    lines' a b t = fst (Map.split (b + 1, 0, 0, 0) (snd (Map.split (a, 0, 0, 0) t)))
