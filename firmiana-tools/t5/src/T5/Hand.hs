-- | The Firmiana written by hand (`lib/` and `kernel/`): its modules, and the functions of other modules that it calls. The translation
-- must keep the types of those (R28).
module T5.Hand (Hand(..), readHand) where

import Control.Monad (filterM, forM)
import Data.Char (isAlphaNum, isLower, isSpace)
import Data.List (isPrefixOf)
import qualified Data.Set as Set
import System.Directory (doesDirectoryExist, listDirectory)
import System.FilePath ((</>), dropExtension, takeExtension)


data Hand = Hand { haModules :: Set.Set String, haCalls :: Set.Set (String, String) }


readHand :: [FilePath] -> IO Hand
readHand dirs = do
  there <- filterM doesDirectoryExist dirs
  files <- concat <$> mapM (go "") there
  texts <- forM files $ \(_, path) -> readFile path
  pure (Hand (Set.fromList (map fst files)) (Set.fromList (concatMap calls texts)))
  where
    go prefix dir = do
      ns <- listDirectory dir
      fmap concat $ forM ns $ \n -> do
        isDir <- doesDirectoryExist (dir </> n)
        if isDir then go (prefix ++ n ++ ".") (dir </> n) else pure [ (prefix ++ dropExtension n, dir </> n) | takeExtension n == ".fmn" ]


-- | What a text may call in the modules that it imports: `M.f`, by the module's name or its alias, and the names that it exposes.
calls :: String -> [(String, String)]
calls text = [ (m, n) | (q, n) <- qualified, (m, as, _) <- imports, q `elem` as ] ++ [ (m, n) | (m, _, ns) <- imports, n <- ns ]
  where
    imports = [ (m, [alias m rest], exposed rest) | l <- lines text, "import " `isPrefixOf` l, m : rest <- [words (drop 7 l)] ]
    alias m = \rest -> case rest of { "as" : a : _ -> a; _ -> m }
    exposed rest = [ n | n@(c : _) <- pieces (unwords (drop 1 (dropWhile (/= "exposing") rest))), isLower c ]
    qualified = [ (q, n) | w <- pieces text, Just (q, n@(c : _)) <- [split w], isLower c ]
    split w = case break (== '.') (reverse w) of { (n, _ : q) | not (null q) -> Just (reverse q, reverse n); _ -> Nothing }
    pieces s = case dropWhile (not . part) s of { [] -> []; r -> let (w, r') = span part r in w : pieces (dropWhile isSpace r') }
    part c = isAlphaNum c || c `elem` "._'"
