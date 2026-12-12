{-# LANGUAGE QuasiQuotes #-}
module PilotPure where

-- Optimize.DecisionTree on made up patterns, with Data.Bag, Data.OneOrMore, Data.NonEmptyList, Data.Index on longer lists than
-- the generated cases have.

import qualified Data.List as List

import qualified AST.Canonical as Can
import qualified AST.Prim.Name as N
import qualified AST.Prim.TypeName as T
import qualified Bytes.Decode as D
import qualified Data.Bag as Bag
import qualified Data.Index as Index
import qualified Data.NonEmptyList as NE
import qualified Data.OneOrMore as OneOrMore
import qualified Data.Utf8 as Utf8
import qualified Elm.ModuleName as ModuleName
import qualified KernelShow as Show
import qualified Optimize.DecisionTree as DT
import qualified Reporting.Annotation as A
import qualified String as S


pureLines :: IO [String]
pureLines =
  do  tests <- mapM (\test -> fmap (either id tested) (D.fromByteString DT.dTest (Show.built (DT.eTest test)))) (concatMap (allTests . compiled) [1 .. 60])
      paths <- mapM (\place -> fmap (either id path) (D.fromByteString DT.dPath (Show.built (DT.ePath place)))) (concatMap (allPaths . compiled) [1 .. 60])
      return
        [ "trees " ++ Show.list (tree . compiled) [1 .. 300]
        , "trees " ++ show (List.foldl' (\sum seed -> (sum * 31 + Show.checksum (Show.hexBytes (tree (compiled seed)))) `mod` 1000000007) 7 [301 .. 5000])
        , "large " ++ show (Show.checksum (Show.hexBytes (tree (DT.compile (branches 5 60 77)))))
        , "dTest " ++ Show.list id tests
        , "dPath " ++ Show.list id paths
        , "Bag " ++ show (List.foldl' (\sum n -> (sum * 31 + n) `mod` 1000000007) 7 (Bag.toList (List.foldl' (\bag n -> Bag.append bag (Bag.one n)) Bag.empty (Show.randoms 100000 5))))
        , "OneOrMore " ++ show (List.foldl' (\sum n -> (sum * 31 + n) `mod` 1000000007) 7 (OneOrMore.destruct (:) (List.foldl' (\more n -> OneOrMore.more (OneOrMore.one n) more) (OneOrMore.one 0) (Show.randoms 100000 6))))
        , "NonEmptyList " ++ show (List.foldl' (\sum n -> (sum * 31 + n) `mod` 1000000007) 7 (NE.toList (NE.sortBy (`mod` 100) (NE.List 5 (Show.randoms 50000 7)))))
        , "Index " ++ show (List.foldl' (\sum n -> (sum * 31 + n) `mod` 1000000007) 7 (Index.indexedMap (\i n -> Index.toMachine i * n) (Show.randoms 100000 8)))
        ]


compiled :: Int -> DT.DecisionTree
compiled seed =
  DT.compile (branches (1 + seed `mod` 3) (1 + seed `mod` 7) seed)


-- | All patterns of a case are of one type, which the seed says; the last branch takes everything.
branches :: Int -> Int -> Int -> [(Can.Pattern, Int)]
branches depth count seed =
  zip (map (\n -> pattern depth seed (Show.random (seed * 1000 + n))) [1 .. count] ++ [at Can.PAnything]) [0 ..]


at :: Can.Pattern_ -> Can.Pattern
at p =
  A.At A.zero p


pick :: Int -> Int -> Int
pick n count =
  (n `div` 65536) `mod` count


child :: Int -> Int -> Int
child seed i =
  Show.random (seed * 37 + i * 101 + 11)


pattern :: Int -> Int -> Int -> Can.Pattern
pattern depth kind seed =
  case pick seed 10 of
    0 -> at Can.PAnything
    1 -> at (Can.PVar [N.ascii|x|])
    2 -> if depth > 0 then at (Can.PAlias (pattern (depth - 1) kind (child seed 1)) [N.ascii|whole|]) else at Can.PAnything
    _ -> if depth <= 0 then at Can.PAnything else shaped depth kind seed


shaped :: Int -> Int -> Int -> Can.Pattern
shaped depth kind seed =
  let
    sub i = pattern (depth - 1) (child kind i) (child seed i)
    same i = pattern (depth - 1) kind (child seed i)
  in
  case pick (Show.random kind) 12 of
    0 -> at (Can.PInt (pick seed 4))
    1 -> at (Can.PChr (toEnum (97 + pick seed 3)))
    2 -> at (Can.PStr (Utf8.fromChars (concat (replicate (pick seed 3) "a\233"))))
    3 -> at (Can.PBool bool (pick (child seed 1) 2 == 0))
    4 -> at (Can.PPair (sub 1) (sub 2))
    5 -> at (Can.PTriple (sub 1) (sub 2) (sub 3))
    6 -> at (Can.PList (map (\_ -> sub 1) [1 .. pick (child seed 5) 4]))
    7 -> at (Can.PCons (sub 1) (same 2))
    8 -> constructor single 0 [sub 1]
    9 -> case pick (child seed 5) 3 of
      0 -> constructor tree3 0 []
      1 -> constructor tree3 1 [sub 1]
      _ -> constructor tree3 2 [same 1, sub 2, same 3]
    10 -> constructor colors (pick (child seed 5) 4) []
    _ -> if pick seed 2 == 0 then at Can.PUnit else at (Can.PRecord [[N.ascii|x|], [N.ascii|y|]])


constructor :: Can.Union -> Int -> [Can.Pattern] -> Can.Pattern
constructor union@(Can.Union _ ctors _ _) i args =
  case drop i ctors of
    Can.Ctor name index _ _ : _ ->
      at (Can.PCtor ModuleName.basics T.maybe union name index (Index.indexedMap (\n arg -> Can.PatternCtorArg n Can.TUnit arg) args))

    [] ->
      at Can.PAnything


bool, single, tree3, colors :: Can.Union
bool = Can.Union [] [ ctor [N.ascii|True|] 0 0, ctor [N.ascii|False|] 1 0 ] 2 Can.Enum
single = Can.Union [] [ ctor [N.ascii|Single|] 0 1 ] 1 Can.Unbox
tree3 = Can.Union [] [ ctor [N.ascii|Leaf|] 0 0, ctor [N.ascii|Twig|] 1 1, ctor [N.ascii|Node|] 2 3 ] 3 Can.Normal
colors = Can.Union [] [ ctor [N.ascii|Red|] 0 0, ctor [N.ascii|Green|] 1 0, ctor [N.ascii|Blue|] 2 0, ctor [N.ascii|Alpha|] 3 0 ] 4 Can.Enum


ctor :: N.Name -> Int -> Int -> Can.Ctor
ctor name i arity =
  Can.Ctor name (iterated i) arity (replicate arity Can.TUnit)


iterated :: Int -> Index.ZeroBased
iterated i =
  if i == 0 then Index.first else Index.next (iterated (i - 1))


tree :: DT.DecisionTree -> String
tree t =
  case t of
    DT.Match goal -> show goal
    DT.Decision p edges fallback ->
      path p ++ "{" ++ List.intercalate "," (map (\(test, sub) -> tested test ++ ">" ++ tree sub) edges) ++ "}" ++ maybe "" (\sub -> "|" ++ tree sub) fallback


path :: DT.Path -> String
path p =
  case p of
    DT.Index i sub -> path sub ++ "." ++ show (Index.toMachine i)
    DT.Unbox sub -> path sub ++ ".u"
    DT.Empty -> "@"


tested :: DT.Test -> String
tested test =
  case test of
    DT.IsCtor (ModuleName.Canonical _ home) name i alts opts -> Show.string (S.join (N.toString name) 0x2E (S.fromChars (show (Index.toMachine i) ++ show alts))) ++ options opts ++ Show.bool (ModuleName.basics == ModuleName.Canonical (ModuleName._package ModuleName.basics) home)
    DT.IsCons -> "cons"
    DT.IsNil -> "nil"
    DT.IsTuple -> "tuple"
    DT.IsInt n -> show n
    DT.IsChr c -> Show.chars [c]
    DT.IsStr s -> Show.builder (Utf8.toBuilder s)
    DT.IsBool b -> Show.bool b


options :: Can.CtorOpts -> String
options opts =
  case opts of
    Can.Normal -> "n"
    Can.Enum -> "e"
    Can.Unbox -> "u"


allTests :: DT.DecisionTree -> [DT.Test]
allTests t =
  case t of
    DT.Match _ -> []
    DT.Decision _ edges fallback -> concatMap (\(test, sub) -> test : allTests sub) edges ++ maybe [] allTests fallback


allPaths :: DT.DecisionTree -> [DT.Path]
allPaths t =
  case t of
    DT.Match _ -> []
    DT.Decision p edges fallback -> p : concatMap (\(_, sub) -> allPaths sub) edges ++ maybe [] allPaths fallback
