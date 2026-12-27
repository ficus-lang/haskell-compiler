{-# OPTIONS_GHC -Wall #-}
{-# LANGUAGE PatternGuards #-}
module Firmiana.Mono.ReuseTree
  ( treesOn
  , cellName
  , tempName
  , inOrder
  , isCellName
  , Opened(..)
  , TreePlan(..)
  , cellArgs
  , planTree
  , placeFor
  , treeReuses
  )
  where


-- REUSE-2, slice 2a (docs/notes/REUSE-2.md, sections 1 and 2): constructor reuse for patterns with nested constructors, literals
-- and enumeration constants.
--
-- S4 (Firmiana.Mono.Reuse) takes a cell apart only when every argument of its pattern is a variable or a wildcard, so
--
--     balance color left key value right =
--       case right of
--         Node Red (Node Red a x b) y c -> ...          ins s = case s of Node Red l k r -> ...
--
-- allocate every node they return. Here a pattern is a TREE of cells. An argument of a constructor or `::` pattern may be
--
--   * a variable or a wildcard, as before;
--   * a test that only reads the field: a literal, an enumeration constant, a constructor without arguments, `[]`;
--   * at a reference field, another cell pattern: an INNER cell;
--   * an alias that the branch does not use around any of these (a used one refuses the pattern, as does any other pattern
--     that binds a reference variable the branch uses).
--
-- The Rc pass (Firmiana.Mono.Rc.Tree) gives each inner cell it takes apart a NAME: its pattern becomes `(pattern) as _ct<N>`, a
-- variable that is the cell. The specialization of the branch is then a chain of the `MSpec` nodes of S4, the root's first and an
-- inner cell's after its parent's:
--
--     MSpec right [.. (_ct7, field 1) ..] tok0 (MSpec _ct7 [a, b] tok1 body)
--
-- By the meaning S4 gave `MSpec`: a unique root gives the count of field 1 to `_ct7`, drops the reference fields nobody takes
-- and becomes the token `tok0`; then `_ct7`, if unique, does the same one level down, and if shared gives each of its used
-- variables a count and loses one. A shared root gives `_ct7` a count, so `_ct7` is shared too: every used variable in it and below
-- it gets a count, the root loses one and there is no token in it or below. (The C generator writes the chain as nested tests,
-- Firmiana.Mono.CGen.SpecTree, which leaves the count and the test of `_ct7` out on that path.)
--
-- Fall-through between arms needs nothing: the tests of a pattern only read, and no count changes and no token exists before
-- an arm has matched completely. A cell that is not opened (no used reference variable in it or below it, no token placed) is one
-- more field that the unique path of its parent drops.
--
-- One token per opened cell. `placeOver` is `placeToken` of S4 run once for each token, root first: it steps over the
-- applications that have a token already, so on every path each token is consumed exactly once (`MReuse` or `MFreeTok`).
-- `FIRMIANA_NO_REUSE_TREES=1` gives the S4 of before.


import Data.Maybe (isJust)
import qualified Data.List as List
import qualified Data.Set as Set
import Firmiana.DevBuild (production)
import Firmiana.Mono.Class
import Firmiana.Mono.Free (patBinders, refClass)
import Firmiana.Mono.Ir
import Firmiana.Mono.Keep (KeepCell, keepCell, keepOn, placeBest)
import Firmiana.Mono.Layout (objSizeClass)
import Firmiana.Mono.Reuse (appCell)
import System.Environment (lookupEnv)
import System.IO.Unsafe (unsafePerformIO)


treesOn :: () -> Bool
treesOn () =
  production () && treesOnEnv


{-# NOINLINE treesOnEnv #-}
treesOnEnv :: Bool
treesOnEnv = unsafePerformIO (fmap (/= Just "1") (lookupEnv "FIRMIANA_NO_REUSE_TREES"))


-- | the variable that is the n-th named inner cell. No name of a program starts with an underscore, and no other pass makes this one
cellName :: Int -> String
cellName n = "_ct" ++ inOrder n


-- | CS-7: the variable or token that is the n-th temporary of the counts in a clone. No name of a program has a `^`; the C name has `_`
-- for it
tempName :: Int -> String
tempName n = "rc^" ++ inOrder n


-- | a counter in a name: the dead variables are dropped in the order of their names, and so in the order in which they were made
inOrder :: Int -> String
inOrder n = let s = show n in replicate (3 - length s) '0' ++ s


isCellName :: String -> Bool
isCellName = List.isPrefixOf "_ct"


-- | a cell that the specialization takes apart: the variable that holds it, the classes of its fields, the variables that take
-- over the count of a field (the used reference variables of its pattern and the names of its opened inner cells, with the index
-- of the field) and its token
data Opened =
  Opened
    { opName :: String
    , opFields :: [Class]
    , opVars :: [(String, Class, Int)]
    , opTok :: Maybe String
    }


data TreePlan =
  TreePlan
    { tpPat :: MPat                    -- the pattern with the opened inner cells named
    , tpCells :: [Opened]              -- the root first, an inner cell after its parent
    , tpBody :: MExpr                  -- the body with the tokens placed
    , tpOwned :: [(String, Class)]     -- the pattern variables that own a count after the specialization
    , tpNext :: Int                    -- the next free number of the name counter
    }


-- the state of the planning: the name counter, and the body with the tokens placed so far
data PS = PS { psN :: Int, psBody :: MExpr }


-- what one argument of a cell pattern gives: its pattern (inner cells named), the entries of its cell's `MSpec`, the variables
-- that become owned and the opened cells in and below it
data Part =
  Part
    { ptPat :: MPat
    , ptVars :: [(String, Class, Int)]
    , ptOwned :: [(String, Class)]
    , ptCells :: [Opened]
    }


boxed :: Class -> Class
boxed c = case c of { CStruct _ -> CRef; _ -> c }


-- | the field classes and the argument patterns of a cell pattern
cellArgs :: MPat -> Maybe ([Class], [MPat])
cellArgs (MPat _ node) =
  case node of
    PCtor _ _ ps | not (null ps) -> Just (map (boxed . mpRep) ps, ps)
    PCons h t -> Just ([boxed (mpRep h), CRef], [h, t])
    _ -> Nothing


withArgs :: MPat -> [MPat] -> MPat
withArgs (MPat c node) qs =
  case node of
    PCtor name tag _ -> MPat c (PCtor name tag qs)
    PCons h t ->
      case qs of
        [h', t'] -> MPat c (PCons h' t')
        _ -> MPat c (PCons h t)
    _ -> MPat c node


-- | the specialization of a case branch whose scrutinee is the owned variable `root`, which dies at the match: `used` are the
-- variables the body uses, `n0` the name counter (tokens are `tempName`s, as the temporaries of the pass). `Nothing` when the
-- pattern is not a tree of cells, or binds a used reference variable where no cell gives it a count.
planTree :: Bool -> Set.Set String -> Int -> String -> MPat -> MExpr -> Maybe TreePlan
planTree reuse used n0 root p b =
  case planCell reuse used root p (PS n0 b) of
    Nothing -> Nothing
    Just (opened, part, ps) -> Just (TreePlan (ptPat part) (opened : ptCells part) (psBody ps) (ptOwned part) (psN ps))


-- one cell: its token first (so the root's is placed before those of the cells below it), then its arguments in order.
-- The result: the cell itself, and a `Part` whose cells are those below it
planCell :: Bool -> Set.Set String -> String -> MPat -> PS -> Maybe (Opened, Part, PS)
planCell reuse used name p ps0 =
  case cellArgs p of
    Nothing -> Nothing
    Just (fcs, args) ->
      let (tok, ps1) = takeToken reuse (keepCell p) fcs ps0
      in
      case planArgs reuse used (zip3 [0 ..] fcs args) ps1 of
        Nothing -> Nothing
        Just (parts, ps2) ->
          Just ( Opened name fcs (concatMap ptVars parts) tok
               , Part (withArgs p (map ptPat parts)) [] (concatMap ptOwned parts) (concatMap ptCells parts)
               , ps2 )


takeToken :: Bool -> Maybe KeepCell -> [Class] -> PS -> (Maybe String, PS)
takeToken reuse cell fcs ps =
  let tok = tempName (psN ps)
      sizeClass = if reuse then objSizeClass fcs else Nothing
  in
  case sizeClass of
    Just k | Just b' <- placeFor cell tok k (psBody ps) -> (Just tok, PS (psN ps + 1) b')
    _ -> (Nothing, ps)


planArgs :: Bool -> Set.Set String -> [(Int, Class, MPat)] -> PS -> Maybe ([Part], PS)
planArgs reuse used args ps =
  case args of
    [] -> Just ([], ps)
    (i, fc, q) : rest ->
      case planArg reuse used i fc q ps of
        Nothing -> Nothing
        Just (part, ps1) ->
          case planArgs reuse used rest ps1 of
            Nothing -> Nothing
            Just (parts, ps2) -> Just (part : parts, ps2)


planArg :: Bool -> Set.Set String -> Int -> Class -> MPat -> PS -> Maybe (Part, PS)
planArg reuse used i fc q ps =
  case mpNode q of
    PVar v
      | not (refClass (mpRep q)) || not (Set.member v used) -> Just (plain, ps)
      | mpRep q == fc -> Just (Part q [(v, fc, i)] [(v, fc)] [], ps)
      | otherwise -> Nothing                         -- a struct variable at a boxed field: its counts are on its leaves
    PAlias q1 a
      | not (Set.member a used) ->
          case planArg reuse used i fc q1 ps of
            Nothing -> Nothing
            Just (part, ps1) -> Just (part { ptPat = MPat (mpRep q) (PAlias (ptPat part) a) }, ps1)
    _ | fc == CRef, mpRep q == CRef, isJust (cellArgs q) ->
          let name = cellName (psN ps)
          in
          case planCell reuse used name q (PS (psN ps + 1) (psBody ps)) of
            Nothing -> Nothing
            Just (opened, part, ps1)
              | isJust (opTok opened) || not (null (opVars opened)) ->
                  Just (Part (MPat CRef (PAlias (ptPat part) name)) [(name, CRef, i)] (ptOwned part) (opened : ptCells part), ps1)
              | otherwise -> Just (plain, ps)        -- nothing to take and no token: the field is dropped with the others
      | null usedRefs -> Just (plain, ps)
      | otherwise -> Nothing
  where
    plain = Part q [] [] []
    usedRefs = [ v | (v, c) <- patBinders q, refClass c, Set.member v used ]


-- | the placement of one token, of the cell `cell`: by kept fields (slice 2c, Firmiana.Mono.Keep), else the first fitting application
placeFor :: Maybe KeepCell -> String -> Int -> MExpr -> Maybe MExpr
placeFor cell tok k = if keepOn () then placeBest tok k cell else placeOver tok k


-- | `Firmiana.Mono.Reuse.placeToken` for one more token: the body with the token (named `tok`, size class `k`) used by the first
-- fitting application on every path that has no token yet; `Nothing` when no path has one. An application that has a token
-- (`MReuse`) is stepped over: its arguments are searched, it is not.
placeOver :: String -> Int -> MExpr -> Maybe MExpr
placeOver tok k = go True
  where
    fits e = case appCell e of { Just cs -> objSizeClass cs == Just k; Nothing -> False }
    wrap e = MExpr (mRep e) (MReuse tok [] e)
    firstOf :: [MExpr] -> Maybe [MExpr]
    firstOf [] = Nothing
    firstOf (x : xs) =
      case go False x of
        Just x' -> Just (x' : xs)
        Nothing -> (x :) <$> firstOf xs
    go :: Bool -> MExpr -> Maybe MExpr
    go tl e =
      let node = MExpr (mRep e)
      in
      case mNode e of
        MCall h args
          | MKernel name _ <- mNode h, name `elem` ["elm/core:Basics.and", "elm/core:Basics.or"] ->
              case args of
                a : rest -> (\a' -> node (MCall h (a' : rest))) <$> go False a
                [] -> Nothing
          | otherwise ->
              case firstOf args of
                Just args' -> Just (node (MCall h args'))
                Nothing | fits e -> Just (wrap e)
                        | otherwise -> Nothing
        MReuse t kept x ->
          case mNode x of
            MCall h args -> (\args' -> node (MReuse t kept (MExpr (mRep x) (MCall h args')))) <$> firstOf args
            _ -> Nothing
        MLetVal n v b ->
          case go False v of
            Just v' -> Just (node (MLetVal n v' b))
            Nothing -> node . MLetVal n v <$> go tl b
        MSeq a b ->
          case go False a of
            Just a' -> Just (node (MSeq a' b))
            Nothing -> node . MSeq a <$> go tl b
        MRecord fs -> (\xs -> node (MRecord (zip (map fst fs) xs))) <$> firstOf (map snd fs)
        MTuple xs -> node . MTuple <$> firstOf xs
        MList xs -> node . MList <$> firstOf xs
        MAccess r f i -> (\r' -> node (MAccess r' f i)) <$> go False r
        MIf bs final -> ifChain tl node bs final
        MCase s bs ->
          case go False s of
            Just s' -> Just (node (MCase s' bs))
            Nothing
              | tl ->
                  let arms = [ (p, arm b) | (p, b) <- bs ]
                  in if any (snd . snd) arms then Just (node (MCase s [ (p, fst a) | (p, a) <- arms ])) else Nothing
              | otherwise -> Nothing
        MFreeTok t b -> node . MFreeTok t <$> go tl b
        _ -> Nothing
    -- an arm in tail position: it uses the token or frees it at its start
    arm :: MExpr -> (MExpr, Bool)
    arm b = case go True b of { Just b' -> (b', True); Nothing -> (MExpr (mRep b) (MFreeTok tok b), False) }
    ifChain tl node bs final =
      case bs of
        [] -> Nothing
        (c, b) : rest ->
          case go False c of
            Just c' -> Just (node (MIf ((c', b) : rest) final))
            Nothing
              | tl ->
                  let (b', usedB) = arm b
                      elseE = if null rest then final else node (MIf rest final)
                      (e', usedE) = arm elseE
                  in if usedB || usedE then Just (node (MIf [(c, b')] e')) else Nothing
              | otherwise -> Nothing


-- | slice 2b, for the borrow inference: would the specialization of this branch (of a case on a variable that dies at the match)
-- place a token?
treeReuses :: Set.Set String -> MPat -> MExpr -> Bool
treeReuses used p b =
  case planTree True used 0 "" p b of
    Just plan -> any (isJust . opTok) (tpCells plan)
    Nothing -> False
