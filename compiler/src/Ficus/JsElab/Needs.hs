{-# OPTIONS_GHC -Wall #-}
module Ficus.JsElab.Needs
  ( Needs
  , nothing
  , never
  , names
  , both
  , orElse
  , given
  , outside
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


-- Ficus.JsElab: what a part of a definition needs to be elaborated without trouble (LET-TIME).
--
-- A use that the elaboration cannot resolve is a trouble, and a let definition with troubles in it or in its scope is tried again
-- as one copy per instance of its uses (Ficus.JsElab.LetChoice).  Trying meant elaborating the scope a second time, inside every
-- enclosing let that did the same: 2^n for n nested scopes.  Instead one walk notes why there is trouble: at the instance being
-- elaborated, a trouble goes away only when certain enclosing let definitions are copied (then a use of them is an ordinary
-- monomorphic name).


import qualified Data.Map as Map
import qualified Data.Set as Set
import qualified AST.Prim.Name as N
import qualified Type.Readout as R
import qualified Type.Recorder.Key as Key



-- | alternatives: there is no trouble when all the let definitions of one of them are copied.  `nothing` (one empty
-- alternative): no trouble; `never` (no alternative): trouble whatever is copied.  No alternative contains another.
newtype Needs =
  Needs [Set.Set N.Name]
  deriving (Eq)


nothing :: Needs
nothing =
  Needs [Set.empty]


never :: Needs
never =
  Needs []


-- | all of these definitions must be copied
names :: Set.Set N.Name -> Needs
names ns =
  Needs [ns]


both :: Needs -> Needs -> Needs
both a b
  | a == nothing = b
  | b == nothing = a
  | otherwise =
      let (Needs xs, Needs ys) = (a, b) in
      smallest [ Set.union x y | x <- xs, y <- ys ]


orElse :: Needs -> Needs -> Needs
orElse a@(Needs xs) b@(Needs ys)
  | null ys = a
  | null xs = b
  | otherwise = smallest (xs ++ ys)


smallest :: [Set.Set N.Name] -> Needs
smallest =
  Needs . foldr add []
  where
    add x kept
      | any (`Set.isSubsetOf` x) kept = kept
      | otherwise = x : filter (not . Set.isSubsetOf x) kept


-- | what is left to need in the scope of `name` when it is copied
given :: N.Name -> Needs -> Needs
given name (Needs xs) =
  smallest (map (Set.delete name) xs)


-- | outside the scope of these definitions, which were not copied
outside :: [N.Name] -> Needs -> Needs
outside ns (Needs xs) =
  Needs [ x | x <- xs, not (any (`Set.member` x) ns) ]


satisfied :: (N.Name -> Bool) -> Needs -> Bool
satisfied copied (Needs xs) =
  any (all copied . Set.toList) xs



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
