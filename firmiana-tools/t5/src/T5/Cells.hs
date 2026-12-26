{-# LANGUAGE LambdaCase #-}
-- | R24, a report: values that read a cell. Firmiana computes every top level value at the start of the program, Haskell when it is first
-- used, so a top level value that reads a cell would see what is in it before the command line is read. Those that are the read
-- itself become functions of () (T5.Late); here are the others whose computation, at the start, may get to a read through what it calls.
module T5.Cells (cellReaders) where

import qualified Data.Map.Strict as Map
import qualified Data.Set as Set

import T5.Fmn
import T5.Lazy


-- | The values among these functions, and how each gets to a read. Followed is only what runs: a call with all its arguments, and what
-- a function that has all of them is given by name (`List.map f xs`), but not a function with too few and not the inside of a lambda.
cellReaders :: [Fn] -> [(String, String, [String])]
cellReaders fns = [ (fnModule f, fnName f, map show' way) | f <- fns, (ps, b) <- [function (fnParams f) (fnBody f)], null ps, Just (_ : way) <- [path Set.empty [(G (fnModule f) (fnName f), 0)]] ]
  where
    bodies = Map.fromList ([ (G (fnModule f) (fnName f), function (fnParams f) (fnBody f)) | f <- fns ]
      ++ [ (L (fnModule f) (locId l), function ps b) | f <- fns, Let ds _ <- universe (fnBody f), Fun l _ ps b <- ds ])
    names = Map.fromList [ (L (fnModule f) (locId l), locBase l) | f <- fns, Let ds _ <- universe (fnBody f), Fun l _ _ _ <- ds ]
    show' = \case { G m n -> m ++ "." ++ n; k -> "local " ++ Map.findWithDefault "?" k names }
    -- functions with the number of arguments that they get; a name that stands alone in a call may get any number
    path :: Set.Set Key -> [(Key, Int)] -> Maybe [Key]
    path seen = \case
      [] -> Nothing
      (k, n) : rest
        | k == G "Kernel.IORef" "peek" -> Just [k]
        | Set.notMember k seen, Just (ps, b) <- Map.lookup k bodies, n >= length ps ->
            case path (Set.insert k seen) (runs (moduleOf k) b) of
              Just way -> Just (k : way)
              Nothing -> path (Set.insert k seen) rest
        | otherwise -> path seen rest
    moduleOf = \case { G m _ -> m; L m _ -> m }
    runs m b = concat [ (k, length as) : [ (k', maxBound) | a <- as, complete k as, (g, _) <- [unApp a], Just k' <- [keyOf m g] ] | (call, h) <- eagerCalls b, Just k <- [keyOf m h], let as = snd (unApp call) ]
    complete k as = maybe True ((<= length as) . length . fst) (Map.lookup k bodies)
