module Main (main) where

import Control.Monad
import Data.List (intercalate, isPrefixOf, sortOn)
import Data.Maybe (mapMaybe)
import qualified Data.Map.Strict as Map
import System.Directory (createDirectoryIfMissing)
import System.Environment
import System.Exit
import System.FilePath ((</>))
import System.Process (readProcess)

import T5.Front
import T5.Project
import T5.Survey
import T5.Types


sourceDirs :: [FilePath]
sourceDirs = ["compiler/src", "builder/src", "src/utils", "terminal/impl", "terminal/src"]


usage :: String
usage = unlines
  [ "t5 survey  --hie DIR --out DIR                 section 1 counts, call graph SCCs, do node types, names used"
  , "run from the root of the compiler; build the HIE files first (see ficus-tools/t5/README.md)"
  ]


main :: IO ()
main = do
  args <- getArgs
  let opt k = lookup k (zip args (drop 1 args))
  case (args, opt "--hie", opt "--out") of
    ("survey" : _, Just hiedir, Just out) -> withProject hiedir (runSurvey out)
    _ -> putStr usage >> exitFailure


withProject :: FilePath -> (Project -> [HMod] -> IO ()) -> IO ()
withProject hiedir act = do
  libdir <- takeWhile (/= '\n') <$> readProcess "ghc" ["--print-libdir"] ""
  withFront libdir [] $ \env -> do
    ms <- listModules "." hiedir sourceDirs
    mods <- forM ms (loadModule hiedir env)
    act (buildProject mods) mods


-- | The design's groups: the first component of a compiler module's name, and one group per other source directory.
groupOf :: HMod -> String
groupOf m
  | "compiler/" `isPrefixOf` hmPath m = takeWhile (/= '.') (hmName m)
  | "builder/" `isPrefixOf` hmPath m = "(builder)"
  | "src/utils" `isPrefixOf` hmPath m = "(src/utils)"
  | otherwise = "(terminal)"


runSurvey :: FilePath -> Project -> [HMod] -> IO ()
runSurvey out proj mods = do
  createDirectoryIfMissing True out
  let counts = [ (m, survey m) | m <- mods ]
      extra = Map.keys (Map.filterWithKey (\k _ -> any (`isPrefixOf` k) ["instance ", "quasiQuote "]) (total (map snd counts)))
      cols = columns ++ extra
      total = Map.unionsWith (+)
      row name path c = intercalate "\t" (name : path : [ show (Map.findWithDefault 0 k c) | k <- cols ])
      groups = Map.fromListWith (++) [ (groupOf m, [c]) | (m, c) <- counts ]
  writeFile (out </> "modules.tsv") $ unlines $
    intercalate "\t" ("module" : "path" : cols) : [ row (hmName m) (hmPath m) c | (m, c) <- counts ] ++ [row "TOTAL" (show (length mods)) (total (map snd counts))]
  let grand = total (map snd counts)
      files k = length (filter (Map.member k . snd) counts)
  writeFile (out </> "totals.tsv") $ unlines $
    "construct\tfiles\thits" : [ intercalate "\t" [k, show (files k), show (Map.findWithDefault 0 k grand)] | k <- cols ]
  writeFile (out </> "groups.tsv") $ unlines $ ("group\tmodules\tlines") :
    [ intercalate "\t" [g, show (length cs), show (Map.findWithDefault 0 "lines" (total cs))] | (g, cs) <- sortOn (negate . Map.findWithDefault 0 "lines" . total . snd) (Map.toList groups) ]

  -- names
  let names = Map.unionsWith (+) (map (libraryNames proj) mods)
  writeFile (out </> "library-names.tsv") $ unlines [ intercalate "\t" [m, n, show c] | ((m, n), c) <- Map.toList names ]

  -- do nodes
  let ds = [ (m, d) | m <- mods, d <- doNodes proj m ]
      monadName t = maybe "(variable)" nrOcc (tyHead t)
      describe d = case dnType d of
        Just (t, how) -> show how ++ "\t" ++ monadName t ++ "\t" ++ showTy t
        Nothing -> "NONE\t\t"
  writeFile (out </> "do-nodes.tsv") $ unlines $ "module\tline\tcolumn\tdirect\tsource\tmonad\ttype" :
    [ intercalate "\t" [hmName m, show l, show c, show (length (dnDirect d)), describe d] | (m, d) <- ds, let (l, c, _, _) = dnPos d ]
  let coverage xs = (length xs, length (filter (not . null . dnDirect) xs), length (mapMaybe dnType xs))
      line who xs = let (n, direct, computed) = coverage xs in who ++ ": " ++ show n ++ " do nodes, type in HIE " ++ show direct ++ ", monad computed " ++ show computed
  putStrLn (line "all modules" (map snd ds))
  forM_ ["Parse.Number", "Canonicalize.Pattern"] $ \w -> putStrLn (line w [ d | (m, d) <- ds, hmName m == w ])
  -- two checks of the computed types: against HIE where it has both, and of every statement against its block
  let known = [ (m, d, t) | (m, d) <- ds, Just (t, _) <- [dnType d] ]
      sameMonad a b = canon (expand proj a) == canon (expand proj b)
      canon t = case fmap nrOcc (tyHead t) of { Just "State" -> Just "StateT"; h -> h }
      both = [ (m, d, t, u) | (m, d, t) <- known, u : _ <- [dnDirect d] ]
      stmts = [ (m, d, t, u) | (m, d, t) <- known, u <- dnStmts d ]
      bad xs = [ hmName m ++ show (dnPos d) ++ " " ++ showTy t ++ " / " ++ showTy u | (m, d, t, u) <- xs, not (sameMonad t u) ]
  putStrLn ("computed against HIE's own type: " ++ show (length both) ++ " compared, " ++ show (length (bad both)) ++ " differ")
  putStrLn ("statements against their block: " ++ show (length stmts) ++ " compared, " ++ show (length (bad stmts)) ++ " differ")
  mapM_ (putStrLn . ("  differs: " ++)) (take 20 (bad both ++ bad stmts))
  forM_ (sortOn (negate . snd) (Map.toList (Map.fromListWith (+) [ (maybe "NONE" (monadName . fst) (dnType d), 1 :: Int) | (_, d) <- ds ]))) $ \(k, n) ->
    putStrLn ("  " ++ pad 14 k ++ show n)

  -- call graph
  let graphs = [ (m, callGraph m) | m <- mods ]
      s f = sum (map (f . snd) graphs)
      describeGroups f = [ show (length g) ++ "\t" ++ hmName m ++ "\t" ++ unwords g | (m, c) <- graphs, g <- f c ]
      biggest = sortOn (negate . (read :: String -> Int) . takeWhile (/= '\t'))
  writeFile (out </> "call-sccs.tsv") (unlines (biggest (describeGroups cgGroups)))
  writeFile (out </> "tail-sccs.tsv") (unlines (biggest (describeGroups tcGroups)))
  putStrLn (show (s cgFunctions) ++ " functions; call graph: " ++ show (s cgSelf) ++ " self recursive, " ++ show (s (length . cgGroups)) ++ " mutual groups ("
    ++ show (s (sum . map length . cgGroups)) ++ " functions); tail calls: " ++ show (s tcSelf) ++ " self, " ++ show (s (length . tcGroups)) ++ " mutual groups (" ++ show (s (sum . map length . tcGroups)) ++ " functions)")
  putStrLn (show (length mods) ++ " modules, " ++ show (Map.findWithDefault 0 "lines" grand) ++ " lines; " ++ out)


pad :: Int -> String -> String
pad n s = s ++ replicate (n - length s) ' '
