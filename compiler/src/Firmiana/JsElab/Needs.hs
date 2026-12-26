{-# OPTIONS_GHC -Wall #-}
module Firmiana.JsElab.Needs
  ( Needs
  , nothing
  , never
  , copying
  , both
  , orElse
  , given
  , outside
  , atSite
  , untouched
  , renamed
  , hopeless
  , satisfied
  , Choice(..)
  , whole
  , Walk(..)
  , Instance(..)
  , Surveyed
  , find
  , insert
  )
  where


-- Firmiana.JsElab: what a part of a definition needs to be elaborated without trouble (LET-TIME).
--
-- A use that the elaboration cannot resolve is a trouble, and a let definition with troubles in it or in its scope is tried again
-- as one copy per instance of its uses (Firmiana.JsElab.LetChoice).  Trying meant elaborating the scope a second time, inside every
-- enclosing let that did the same: 2^n for n nested scopes.  Instead one walk notes for each trouble what could take it away:
--
--   * copying a let definition in scope: a use of it is then an ordinary monomorphic name, and it is no longer generalized
--     over the variable that a `==` compares at;
--   * another instance of an enclosing copy: only when it gives a type variable of the place another type.  Whether the trouble
--     is then gone is seen by elaborating at that instance; what is noted here tells when trying is useless.


import qualified Data.Map as Map
import qualified Data.Set as Set
import qualified AST.Prim.Name as N
import qualified Type.Readout as R
import qualified Type.Recorder.Key as Key



-- | one clause per trouble, all must hold: one of the let definitions is copied, or one of the type variables gets another type.
-- At the instance that was elaborated no variable does, so there the needs are exact for every choice of copies; at another
-- instance they are necessary (it can have troubles of its own).
newtype Needs =
  Needs (Set.Set Clause)
  deriving (Eq)


type Clause =
  (Set.Set N.Name, Set.Set String)


nothing :: Needs
nothing =
  Needs Set.empty


never :: Needs
never =
  Needs (Set.singleton (Set.empty, Set.empty))


-- | all of these let definitions are copied
copying :: Set.Set N.Name -> Needs
copying names =
  if Set.null names then never else Needs (Set.map (\n -> (Set.singleton n, Set.empty)) names)


both :: Needs -> Needs -> Needs
both a@(Needs xs) b@(Needs ys)
  | a == never || b == never = never
  | otherwise = Needs (Set.union xs ys)


orElse :: Needs -> Needs -> Needs
orElse (Needs xs) (Needs ys)
  | Set.null onlyX || Set.null onlyY = Needs common
  | implies onlyY onlyX = Needs (Set.union common onlyX)
  | implies onlyX onlyY = Needs (Set.union common onlyY)
  | otherwise = Needs (Set.union common (smallest [ (Set.union a c, Set.union b d) | (a, b) <- Set.toList onlyX, (c, d) <- Set.toList onlyY ]))
  where
    common = Set.intersection xs ys
    onlyX = Set.difference xs common
    onlyY = Set.difference ys common
    implies strong weak = all (\w -> any (`within` w) strong) weak


within :: Clause -> Clause -> Bool
within (a, b) (c, d) =
  Set.isSubsetOf a c && Set.isSubsetOf b d


smallest :: [Clause] -> Set.Set Clause
smallest =
  Set.fromList . foldr add []
  where
    add x kept
      | any (`within` x) kept = kept
      | otherwise = x : filter (not . within x) kept


mapClauses :: (Clause -> Clause) -> Needs -> Needs
mapClauses f (Needs xs) =
  let ys = Set.map f xs in
  if Set.member (Set.empty, Set.empty) ys then never else Needs ys


-- | what is left to need in the scope of `name` when it is copied
given :: N.Name -> Needs -> Needs
given name (Needs xs) =
  Needs (Set.filter (Set.notMember name . fst) xs)


-- | outside the scope of these definitions, which were not copied
outside :: [N.Name] -> Needs -> Needs
outside names =
  mapClauses (\(a, b) -> (foldr Set.delete a names, b))


-- | the troubles of one place: its type variables, and the let definition that it uses
atSite :: Set.Set String -> [N.Name] -> Needs -> Needs
atSite vars used =
  mapClauses (\(a, b) -> (Set.union (Set.fromList used) a, Set.union vars b))


-- | the troubles that stay when these variables get other types
untouched :: Set.Set String -> Needs -> Needs
untouched vars (Needs xs) =
  Needs (Set.filter (Set.null . Set.intersection vars . snd) xs)


-- | the variables of a copied definition stand for what its uses give them: `vars` are the variables in the types of the uses
renamed :: Set.Set String -> Set.Set String -> Needs -> Needs
renamed own vars =
  mapClauses (\(a, b) -> (a, if Set.null (Set.intersection own b) then b else Set.union vars (Set.difference b own)))


-- | no choice of copies takes away every trouble
hopeless :: Needs -> Bool
hopeless (Needs xs) =
  any (Set.null . fst) xs


satisfied :: (N.Name -> Bool) -> Needs -> Bool
satisfied copied (Needs xs) =
  all (any copied . Set.toList . fst) xs



-- LET DEFINITIONS


-- | what the two ways to elaborate a let definition and its scope need: as it is, and as one copy per instance
data Choice =
  Choice
    { _asItIs :: Needs
    , _copied :: Needs
    }


whole :: Choice -> Needs
whole (Choice asItIs copied) =
  orElse asItIs copied


-- | how the walk treats a let definition
data Walk
  = Choose     -- ^ by its Choice, surveyed first when it is not known
  | Survey     -- ^ as it is, noting the Choice; the result is good when there was no trouble at all
  | Dry        -- ^ for the needs only, the result is dropped
  deriving (Eq)


-- | what the Choice of a definition depends on besides its place: the types that the enclosing copies give the variables of
-- its scope, and the definitions generalized over a variable that occurs there
data Instance =
  Instance [(String, R.TType)] [(String, Set.Set N.Name)]


type Surveyed =
  Map.Map Key.DefKey [(Instance, Choice)]


find :: Key.DefKey -> Instance -> Surveyed -> Maybe Choice
find key inst surveyed =
  case filter (same inst . fst) (Map.findWithDefault [] key surveyed) of
    (_, choice) : _ -> Just choice
    [] -> Nothing
  where
    same (Instance s1 g1) (Instance s2 g2) =
      map fst s1 == map fst s2 && and (zipWith R.eqT (map snd s1) (map snd s2)) && g1 == g2


insert :: Key.DefKey -> Instance -> Choice -> Surveyed -> Surveyed
insert key inst choice =
  Map.insertWith (++) key [(inst, choice)]
