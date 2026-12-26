{-# LANGUAGE LambdaCase #-}
-- | R16: `show` at a type of the project that derives Show. The derived `toString` of Firmiana prints records, negative numbers
-- and constructors in Elm's way, so that the module of the type gets a function `showsPrecT : Bool -> T -> String` that prints
-- what GHC prints: only for types that something shows.
module T5.Shows (showProject, showFunctions) where

import Data.List (isPrefixOf, stripPrefix)
import qualified Data.Map.Strict as Map
import qualified Data.Set as Set

import T5.Fmn
import T5.Front
import T5.Monads
import T5.Names
import T5.Numbers
import T5.Project


prefix :: String
prefix = "showsPrec"


-- | The function for a type, which takes `nested` first. `ref` makes a reference to a name of a module of the project.
showProject :: Project -> (String -> String -> Ref) -> QName -> Maybe Exp
showProject p ref q@(m, t)
  | printable p Set.empty [q] = Just (Var (ref m (prefix ++ t)))
  | otherwise = Nothing


-- | Can all parts be shown? Types with variables and infix constructors have no rule.
printable :: Project -> Set.Set QName -> [QName] -> Bool
printable p = go
  where
    go _ [] = True
    go seen (q : qs)
      | q `Set.member` seen = go seen qs
      | otherwise = case Map.lookup q (prShows p) of
          Nothing -> False
          Just cs -> all known cs && go (Set.insert q seen) (concatMap (concatMap inside . snd) cs ++ qs)
    known (c, ts) = not (":" `isPrefixOf` ciName c) && ciArity c == length ts && all (maybe False (const True) . showAt p anything True) ts
    anything q = if Map.member q (prShows p) then Just (Str "") else Nothing
    inside t = case deepExpand p t of
      TyCon c as | Just q <- qname c, Map.member q (prTypes p) -> [q]
                 | otherwise -> concatMap inside as
      _ -> []


-- | The functions that a set of names (module, Firmiana name) needs, with those that they call. `conName` renames constructors.
showFunctions :: Project -> (QName -> String) -> (QName -> String) -> (String -> String -> String -> Ref) -> Set.Set (String, String) -> Map.Map QName Top
showFunctions p conName typeName refFrom = go Map.empty . needed
  where
    needed names = [ (m, t) | (m, n) <- Set.toList names, Just t <- [stripPrefix prefix n], Map.member (m, t) (prShows p) ]
    go done = \case
      [] -> done
      q : qs | Map.member q done -> go done qs
             | otherwise -> go (Map.insert q (function q) done) (concat [ ts | (_, as) <- Map.findWithDefault [] q (prShows p), ts <- map inside as ] ++ qs)
    inside t = case deepExpand p t of
      TyCon c as | Just q <- qname c, Map.member q (prShows p) -> [q]
                 | otherwise -> concatMap inside as
      _ -> []

    function q@(m, t) = TopFun (prefix ++ t) (Just (TFun bool (TFun (TCon (Ref "" Nothing (typeName q)) []) string))) [PVar nested, PVar value] $
      case Map.lookup q (prTypes p) of
        Just ti | tiAlias ti, (c, ts) : _ <- cons, Just fs <- ciFields c -> record c fs ts value
        _ -> Case (Local value) (map alternative cons)
      where
        cons = Map.findWithDefault [] q (prShows p)
        alternative (c, ts) = case ciFields c of
          Just fs -> (PCon (con c) [PVar fields], record c fs ts fields)
          Nothing | null ts -> (PCon (con c) [], Str (ciName c))
                  | ls <- [ loc (10 + i) "part" | i <- [1 .. length ts] ] ->
                      (PCon (con c) (map PVar ls), call "constructor" [Local nested, Str (ciName c), foldr1 (\a b -> Bin "++" a (Bin "++" (Str " ") b)) (zipWith (shown True) ts (map Local ls))])
        record c fs ts x = call "record" [Local nested, Str (ciName c), Lst [ Tup [Str f, shown False u (Get (Local x) (fieldName f))] | (f, u) <- zip fs ts ]]
        con c = Ref "" Nothing (conName (m, ciName c))
        shown n u x = case showAt p (\(m', t') -> Just (Var (refFrom m m' (prefix ++ t')))) n u of
          Just f -> App f [x]
          Nothing -> Str "?"      -- `printable` has looked

    call n = App (Var (Ref "T5.Show" (Just "T5.Show") n))
    loc i = Loc (negate (7500000000000 + i))
    nested = loc 1 "nested"; value = loc 2 "value"; fields = loc 3 "fields"
    bool = TCon (Ref "Basics" Nothing "Bool") []
    string = TCon (Ref "String" Nothing "String") []
