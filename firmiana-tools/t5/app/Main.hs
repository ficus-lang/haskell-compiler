{-# LANGUAGE LambdaCase #-}
module Main (main) where

import Control.Monad
import Data.Graph (SCC(..), stronglyConnComp)
import Data.List (intercalate, isInfixOf, isPrefixOf, nub, partition, sortOn)
import Data.Maybe (fromMaybe, isJust, mapMaybe)
import qualified Data.Map.Strict as Map
import qualified Data.Set as Set
import System.Directory (createDirectoryIfMissing, doesDirectoryExist, doesFileExist, listDirectory)
import System.Environment
import System.Exit
import System.FilePath ((</>), dropExtension, makeRelative, takeDirectory, takeExtension)
import System.Process (readProcess)

import T5.Cells (cellReaders)
import T5.Embedded (embeddedModule, embeddings)
import T5.Equality
import T5.Expect (appendExpect, parseExpect)
import T5.Fmn (Exp(..), Issue(..), Kind(..), Ref(..), Top(..))
import T5.Front
import T5.Hand
import T5.Endless
import T5.Held
import T5.InIO
import T5.Delay
import qualified T5.Lazy as Lazy
import T5.Lazy (Cost(..), Target(..), plCost, plFunction, plInside, plLine, plModule, plTarget, plText, plWhere)
import T5.Module
import T5.Names
import T5.Project
import T5.Reach
import T5.Settle
import T5.Shows
import T5.Survey
import T5.Translate (Cx(..), Emitted(..), conName, derivedDecls, refIn, typeName, genericParams, translateDecls, traverseKey)
import T5.Generic
import T5.Types

import GHC.Hs
import GHC.Types.Name.Occurrence (occNameString)
import GHC.Types.Name.Reader (rdrNameOcc)
import GHC.Types.SrcLoc


-- | `src/sequential`: the modules ThreadSafe.* without threads (T5-A5); the HIE files come from a build with `-fsequential`.
sourceDirs :: [FilePath]
sourceDirs = ["compiler/src", "builder/src", "src/utils", "src/sequential", "terminal/impl", "terminal/src"]


usage :: String
usage = unlines
  [ "t5 survey  --hie DIR --out DIR                 section 1 counts, call graph SCCs, do node types, names used"
  , "t5 translate --hie DIR --out DIR [--names FILE] [--expect DIR] [--subset] [--lib DIR] MODULE..."
  , "                                              --expect: DIR/A/B.expect holds the {-# EXPECT expr #-} pragmas of module A.B (T5.Expect)"
  , "                                              --assume: with --subset, for checking: what is not mapped exists without a body"
  , "                                              write the Firmiana modules and t5-report.txt; exit code 2 when UNMAPPED"
  , "                                              MODULE `all`: every module that is not a kernel module"
  , "t5 preview --hie DIR --out DIR [--names FILE]  run the rules over every module and count what is not mapped"
  , "t5 kernel-io --out FILE [--names FILE]        the module Kernel.IO with the types of t5-io.tsv and no bodies"
  , "run from the root of the compiler; build the HIE files first (see firmiana-tools/t5/README.md)"
  ]


main :: IO ()
main = do
  args <- getArgs
  let opt k = lookup k (zip args (drop 1 args))
  case (args, opt "--hie", opt "--out") of
    ("survey" : _, Just hiedir, Just out) -> withProject hiedir (runSurvey out)
    ("translate" : rest, Just hiedir, Just out) -> do
      table <- loadNames (fromMaybe defaultTable (opt "--names"))
      hand <- byHand (opt "--names")
      lib <- maybe (pure Set.empty) libModules (opt "--lib")
      withProject hiedir (settled $ runTranslate table hand { haModules = Set.union lib (haModules hand) } out (opt "--expect") ("--subset" `elem` rest) ("--assume" `elem` rest) lib (positional rest))
    ("preview" : _, Just hiedir, Just out) -> do
      table <- loadNames (fromMaybe defaultTable (opt "--names"))
      hand <- byHand (opt "--names")
      withProject hiedir (settled $ runPreview table hand out)
    ("comparisons" : _, Just hiedir, Just out) -> withProject hiedir (runComparisons out)
    ("kernel-io" : _, _, Just out) -> do
      text <- kernelModule (ioTable (fromMaybe defaultTable (opt "--names")))
      createDirectoryIfMissing True (takeDirectory out)
      writeFile out text
    _ -> putStr usage >> exitFailure


-- | R17: every Eq and Ord that a name gets at a type with more than lists, numbers and texts in it, and whether Firmiana compares the same.
runComparisons :: FilePath -> Project -> [HMod] -> IO ()
runComparisons out proj mods = do
  createDirectoryIfMissing True out
  let all' = [ (m, u) | m <- mods, u <- comparisons m ]
      some = [ (m, u, ws) | (m, u) <- all', let ws = inside proj (usType u), not (null ws) || isJust (differs proj u) ]
  writeFile (out </> "t5-comparisons.tsv") (unlines ("module\tline\tcolumn\tname\tclass\tcontains\tdiffers\ttype" :
    [ intercalate "\t" [hmName m, show l, show c, usName u, usClass u, intercalate "," ws, fromMaybe "-" (differs proj u), showTy (usType u)]
    | (m, u, ws) <- some, let (l, c, _, _) = usPos u ]))
  putStrLn (show (length all') ++ " comparisons, " ++ show (length some) ++ " at types of interest")


-- | `lib/` and `kernel/` are beside the table of names.
byHand :: Maybe FilePath -> IO Hand
byHand names = readHand [ takeDirectory (fromMaybe defaultTable names) </> d | d <- ["lib", "kernel"] ]


-- | With the types of local functions that are used at one type only.
settled :: (Project -> [HMod] -> IO ()) -> Project -> [HMod] -> IO ()
settled act p mods = act p (map (settle p) mods)


defaultTable :: FilePath
defaultTable = "firmiana-tools/t5/t5-names.tsv"


positional :: [String] -> [String]
positional = \case
  "--subset" : r -> positional r
  "--assume" : r -> positional r
  ('-' : '-' : _) : _ : r -> positional r
  x : r -> x : positional r
  [] -> []


-- | The hand written Firmiana modules that a subset may import.
libModules :: FilePath -> IO (Set.Set String)
libModules dir = Set.fromList <$> go dir
  where
    go d = do
      ns <- listDirectory d
      fmap concat $ forM ns $ \n -> do
        isDir <- doesDirectoryExist (d </> n)
        if isDir then go (d </> n) else pure [ map slash (dropExtension (makeRelative dir (d </> n))) | takeExtension n == ".fmn" ]
    slash c = if c == '/' then '.' else c


-- | Modules written by hand in Firmiana (decision 5), and the store of the type checker that the translation does not use
-- (T5-A4: Type.Store.Persistent): the preview does not count them.
isKernel :: String -> Bool
isKernel m = m `elem`
  [ "AST.Prim.Name", "AST.Prim.Module", "AST.Prim.Operator", "AST.Prim.TypeName", "AST.Prim.TypeVar", "Data.Utf8", "Elm.String", "Json.String", "String", "Bytes", "Buffer", "Literals", "Parse.Primitives", "Parse.Shader", "Crash", "Firmiana.JsonMode", "Firmiana.CacheStamp", "Firmiana.RegistryFile", "Firmiana.ResolveTrace", "Firmiana.TextScan", "ThreadSafe.Context"
  , "File", "Type.Store.Mutable", "Array", "Data.Map.Utils"
  -- T5-E1: no HTTP yet (refused), the system's zlib, chmod by Kernel.IO
  , "Http", "Gzip", "Chmod"
  -- WIN-D3: duplicated handles, times, text with an encoding (`run` and `test`)
  , "CommandIO"
  -- WIN-D4a: execv (`gui`)
  , "ExecHost"
  -- WIN-D4b1: the line input of `repl` (plain lines)
  , "ReplInput"
  -- WIN-D4b3: the server of `reactor` (Snap; Kernel.Serve over t5_serve.c) and its files (C arrays that assets.py writes)
  , "Develop.Serve", "Develop.StaticFiles"
  -- PG-3: the server, child and system of `playground` (Kernel.Serve with POST, t5_playground.c) and the files of its page
  , "Playground.Host", "Playground.Assets"
  -- L5: the framing of `lsp` over t5_lsp.c, and its child checks and clock (t5_playground.c)
  , "Lsp.Transport", "Lsp.Host"
  -- H22-3: the compile time evaluator's Float and String kernels on the runtime's own operations
  , "Firmiana.Mono.Eval.Real", "Firmiana.Mono.Eval.Text"
  -- Template Haskell that runs when the Haskell compiler is built: T5.Embedded and Kernel.Keyword are in its place
  , "Firmiana.Mono.Embed", "Firmiana.BuildGit", "Parse.Keyword_TH", "Develop.StaticFiles_TH" ] || "Bytes." `isPrefixOf` m


-- | Kernel modules that only say that something is not supported yet. Their names are counted, apart from UNMAPPED.
refusedForNow :: [String]
refusedForNow = ["Parse.Shader"]


-- | What `make` to C needs: the command itself, and the command line's own parser with the description of the command.
roots :: [(String, String)]
roots = [("Make", "run"), ("Terminal", "app"), ("Main", "make"), ("SelfMain", "main")]


-- | Output that is not C (JavaScript, HTML, WASM), and what an ordinary `make` with its packages in place does not do.
notForC :: String -> Bool
notForC m = any (`isPrefixOf` m) ["Generate.JavaScript", "Generate.Html", "Firmiana.Js", "Firmiana.ScriptEscape", "Firmiana.Mono.Wasm", "Wasm", "WebHtml", "HostReactor", "Gui", "Http", "Publish", "Bump"]


-- | The translation context of every module. R18's parameter lists belong to all of them: a caller must know what the
-- generic function it calls wants.
contexts :: Table -> Project -> [HMod] -> HMod -> Cx
contexts table proj mods = \m -> all' Map.! hmName m
  where
    all' = Map.fromList [ (hmName m, cx m) | m <- mods ]
    modules = Map.fromList [ (hmName x, moduleFor x) | x <- mods ]
    cx m = Cx proj m table modules (hmName m) (aliases m) (recursive m) generics Nothing
    aliases m = Map.fromList [ (moduleNameString (unLoc (ideclName i)), moduleNameString (unLoc a)) | L _ i <- hsmodImports (hmAst m), Just a <- [ideclAs i] ]
    recursive m = let c = callGraph m in Set.fromList (map (reverse . takeWhile (/= '/') . reverse) (cgSelfNames c ++ concat (cgGroups c)))

    generics = Map.fromList [ (q, if q `Set.member` knotted then Left "mutually recursive generic functions" else genericParams (all' Map.! fst q) q) | q <- keys ]
    keys = Map.keys (prGenerics proj) ++ [ traverseKey q | (q, cs) <- Map.toList (prInstances proj), Map.member "Traversable" cs ]
    knotted = Set.fromList (concat [ qs | CyclicSCC qs <- stronglyConnComp [ (q, q, calls q) | q <- keys ], length qs > 1 ])
    calls (m, f) = [ q | L _ (ValD _ FunBind { fun_id = n, fun_matches = mg }) <- hsmodDecls (hmAst (cxMod (all' Map.! m))), occNameString (rdrNameOcc (unLoc n)) == f
                       , q <- mentioned (cxMod (all' Map.! m)) mg, Map.member q (prGenerics proj) ]


mentioned :: HMod -> MatchGroup GhcPs (LHsExpr GhcPs) -> [QName]
mentioned m = foldTree (on (\(x :: LHsExpr GhcPs) -> case x of
  L _ (HsVar _ n) | Just i <- identAt (hmHie m) (posOf (locA n)) (occNameString (rdrNameOcc (unLoc n))), Just q <- qname (idName i) -> [q]
  _ -> []))


-- | All modules, with the list functions of the project's monads (R11) that something uses, and with what Haskell computes only
-- where it is used delayed (R28). The places that R28 looked at. `hand`: the Firmiana written by hand.
translated :: Hand -> (HMod -> Cx) -> [HMod] -> ([(HMod, (Cx, [Emitted]))], [(Lazy.Place, Verdict)], [Held])
translated hand cxOf mods = ([ (m, (cx, map (refused (firmianaName cx m)) (put es tops))) | ((m, (cx, es)), tops) <- zip strict units' ], verdicts, held)
  where
    strict = [ (m, (cx, concatMap (withShow cx m) (derivedDecls cx used es))) | (m, cx, es) <- plain ]
    put es tops = [ e { emTop = t } | (e, t) <- zip es tops ]
    -- what would not stop in Firmiana (T5.Endless)
    refused m e = case emTop e of
      TopFun n t ps b | Set.member (m, n) never -> let i = Issue Unmapped "R20" "calls itself on every path" (emPos e) in e { emTop = TopFun n t ps (App (Hole i) [b]), emIssues = i : emIssues e }
      _ -> e
    never = endless [ (firmianaName cx m, t) | ((m, (cx, _)), tops) <- zip strict units', not (isKernel (hmName m)), t <- tops ]
    (units', verdicts, held) = delayed (haCalls hand) synonyms [ Unit (firmianaName cx m) (isKernel (hmName m) || Set.member (firmianaName cx m) (haModules hand)) [ (l, emTop e) | e <- es, let (l, _, _, _) = emPos e ] | (m, (cx, es)) <- strict ]
    synonyms = Map.fromList [ ((firmianaName cx m, n), t) | (m, (cx, es)) <- strict, e <- es, TopAlias n _ t <- [emTop e] ]
    firmianaName cx m = Map.findWithDefault (hmName m) (hmName m) (cxModules cx)
    -- R16: after the type that they show
    withShow cx m e = e : [ Emitted top [] (emPos e) True | t <- Map.findWithDefault [] (hmName m) showing, isType (typeName cx (hmName m, t)) (emTop e), Just top <- [Map.lookup (hmName m, t) shows'] ]
    isType t = \case { TopType n _ _ _ _ -> n == t; TopAlias n _ _ -> n == t; _ -> False }
    showing = Map.fromListWith (++) [ (h, [t]) | (h, t) <- Map.keys shows' ]
    shows' = case plain of
      [] -> Map.empty
      (_, cx, _) : _ -> showFunctions (cxProj cx) (named conName) (named typeName) (\from h -> refIn (contextOf from) h) used
    named f q = f (contextOf (fst q)) q
    contextOf h = fromMaybe (error ("no module " ++ h)) (Map.lookup h contextsOf)
    contextsOf = Map.fromList [ (hmName m, cx) | (m, cx, _) <- plain ]
    plain = [ (m, cx, [ e { emTop = programMain (hmName m) (emTop e) } | e <- compared m cx (translateDecls cx) ]) | m <- mods, let cx = cxOf m ]
    -- R17: what Firmiana would compare in another way (T5.Equality)
    compared m cx es = if isKernel (hmName m) then es else refuse (cxProj cx) m es
    used = Set.fromList [ (home, refName r) | (m, cx, es) <- plain, let back = Map.fromList [ (f, h) | (h, f) <- Map.toList (cxModules cx) ], e <- es, r <- Set.toList (refsOf (emTop e))
                        , home <- if refHome r == "" then [hmName m] else maybe [] pure (Map.lookup (refHome r) back) ]


-- | `--expect DIR`: DIR/Compiler/Data/Index.expect belongs to the module Compiler.Data.Index (T5.Expect).
expectAppended :: Maybe FilePath -> String -> String -> IO String
expectAppended Nothing _ text = pure text
expectAppended (Just dir) name text = do
  let rel = map (\c -> if c == '.' then '/' else c) name ++ ".expect"
  there <- doesFileExist (dir </> rel)
  if not there then pure text else do
    sidecar <- readFile (dir </> rel)
    case parseExpect sidecar >>= appendExpect (dir </> rel) text of
      Left e -> putStrLn (rel ++ ": " ++ e) >> exitFailure
      Right t -> pure t


showIssue :: HMod -> Issue -> String
showIssue m i = kind ++ " " ++ isRule i ++ " " ++ isWhat i ++ " at " ++ hmPath m ++ ":" ++ show l ++ ":" ++ show c
  where
    (l, c, _, _) = isPos i
    kind = case isKind i of { Unmapped -> "UNMAPPED"; Pending -> "PENDING"; Note -> "NOTE" }


runTranslate :: Table -> Hand -> FilePath -> Maybe FilePath -> Bool -> Bool -> Set.Set String -> [String] -> Project -> [HMod] -> IO ()
runTranslate table hand out expectDir sub assumed lib wanted proj mods = do
  let chosen = if wanted == ["all"] then [ m | m <- mods, assumed || not (isKernel (hmName m)) ] else [ m | w <- wanted, m <- mods, hmName m == w ]
      unknown = [ w | w <- wanted, w /= "all", w `notElem` map hmName mods ]
      everything = Map.fromList [ (hmName m, x) | (m, x) <- let (all_, _, _) = translated hand (contexts table proj mods) mods in all_ ]
      prepared = [ everything Map.! hmName m | m <- chosen ]
      outputs | sub = jointSubset (Map.insert "Embedded" Nothing (Map.fromSet (const Nothing) lib)) (if assumed then [ (cx, map assume es) | (cx, es) <- prepared ] else prepared)
              | otherwise = [ translateModule cx es (Request False Map.empty) | (cx, es) <- prepared ]
  unless (null unknown) $ putStrLn ("no such module: " ++ unwords unknown) >> exitFailure
  report <- forM (zip chosen outputs) $ \(m, o) -> do
    let file = out </> map (\c -> if c == '.' then '/' else c) (ouName o) ++ ".fmn"
        n k = length [ () | i <- ouIssues o, isKind i == k ]
    createDirectoryIfMissing True (takeDirectory file)
    -- T5-EXPECT: the sidecar of the module, when there is one, is appended to what is written (the sidecar itself is not changed)
    text <- expectAppended expectDir (ouName o) (ouText o)
    writeFile file text
    let summary = hmName m ++ ": " ++ show (ouDecls o) ++ " declarations, " ++ show (n Unmapped) ++ " UNMAPPED, " ++ show (n Pending) ++ " PENDING, "
          ++ show (n Note) ++ " notes" ++ (if sub then ", left out " ++ show (length (ouDropped o)) else "") ++ " -> " ++ file
    putStrLn summary
    pure (n Unmapped + n Pending, [summary] ++ map (("  " ++) . showIssue m) (ouIssues o) ++ [ "  LEFT OUT " ++ a ++ ": " ++ b | (a, b) <- ouDropped o ])
  when (any (("\nimport Embedded\n" `isInfixOf`) . ouText) outputs) $ writeFile (out </> "Embedded.fmn") =<< embeddedModule (embeddings mods)
  writeFile (out </> "t5-report.txt") (unlines (concatMap snd report))
  let keptNames p = [ hmName m ++ "\t" ++ show d | (m, (_, es), o) <- zip3 chosen prepared outputs, e <- es, p m e, d : _ <- [Set.toList (allDefined [e])], d `Set.member` ouDefined o ]
      kept = length . keptNames
      mapped m e = not (isKernel (hmName m)) && fullyMapped (emTop e)
  when sub $ writeFile (out </> "t5-kept.tsv") (unlines (keptNames (\_ _ -> True)))
  when sub $ putStrLn (show (kept (\_ _ -> True)) ++ " declarations (" ++ show (sum (map (Set.size . ouDefined) outputs)) ++ " names) kept in " ++ show (length outputs) ++ " modules")
  -- of the declarations that are there, how many are translated and not only assumed
  when assumed $ putStrLn (show (kept mapped) ++ " of " ++ show (length [ () | (m, (_, es)) <- zip chosen prepared, e <- es, mapped m e ]) ++ " fully mapped declarations outside the kernel modules among them")
  when (any ((> 0) . fst) report) (exitWith (ExitFailure 2))


runPreview :: Table -> Hand -> FilePath -> Project -> [HMod] -> IO ()
runPreview table hand out proj mods = do
  createDirectoryIfMissing True out
  let (everything, verdicts, held) = translated hand (contexts table proj mods) mods
      results = [ (m, translateModule cx es (Request False Map.empty)) | (m, (cx, es)) <- everything ]
      mapped = [ hmName m ++ "\t" ++ concatMap show (take 1 (Set.toList (allDefined [e]))) | (m, (_, es)) <- everything, not (isKernel (hmName m)), e <- es, fullyMapped (emTop e) ]
      (kernel, rest) = partition (isKernel . hmName . fst) results
      later = filter ((`elem` refusedForNow) . hmName . fst) kernel
      issues k rs = [ (i, m) | (m, o) <- rs, i <- ouIssues o, isKind i == k ]
      tally xs = sortOn (negate . snd) (Map.toList (Map.fromListWith (+) [ (general (isRule i, isWhat i), 1 :: Int) | (i, _) <- xs ]))
      perModule k = sortOn (negate . snd) [ (hmName m, length [ () | i <- ouIssues o, isKind i == k ]) | (m, o) <- rest ]
      clean = [ m | (m, o) <- rest, all ((== Note) . isKind) (ouIssues o) ]
  writeFile (out </> "t5-mapped.tsv") (unlines mapped)
  let decls = [ (m, declsOf m) | m <- mods ]
      whole = Set.insert ("Main", "main") (reachable isKernel decls roots)
      native = Set.insert ("Main", "main") (reachable (\m -> isKernel m || notForC m) decls roots)
      place m l = case declAt (declsOf m) l of
        Just d | null [ () | (a, b, _) <- instancesOf (declsOf m), l >= a, l <= b ] -> (d, ((hmName m, d) `Set.member`))
               | otherwise -> (d, \s -> any (`Set.member` s) (concat [ hs | (a, b, hs) <- instancesOf (declsOf m), l >= a, l <= b ]))
        Nothing -> ("-", const True)
  -- for causes.py: `c`: what Make.run needs for C output, `make`: for the other outputs, `other`: other commands
  writeFile (out </> "t5-unmapped.tsv") (unlines ("need\tmodule\tline\tdeclaration\trule\twhat" :
    [ intercalate "\t" [ if needed native && not (notForC (hmName m)) then "c" else if needed whole then "make" else "other", hmName m, show l, d, isRule i, isWhat i ]
    | (i, m) <- issues Unmapped rest ++ issues Pending rest, let (l, _, _, _) = isPos i, let (d, needed) = place m l ]
    ++ [ intercalate "\t" [ "later", hmName m, show l, fst (place m l), isRule i, isWhat i ] | (i, m) <- issues Unmapped later, let (l, _, _, _) = isPos i ]))
  -- T5.Lazy and T5.Delay: what Haskell computes only when it is used, and what becomes of it
  let compiled = [ (cx, m, es) | (m, (cx, es)) <- everything, not (isKernel (hmName m)) ]
      back = Map.fromList [ (cxModules cx Map.! hmName m, m) | (cx, m, _) <- compiled ]
      rows = nub [ (need, if plInside p then "inside" else kind (plTarget p), maybe "" coClass (plCost p), how v, lazyRow p v m) | (p, v) <- verdicts
                 , let m = back Map.! plModule p, let (_, needed) = place m (plLine p)
                 , let need = if needed native && not (notForC (hmName m)) then "c" else if needed whole then "make" else "other" ]
      kind = \case { Param _ _ -> "argument"; Value _ _ _ -> "let"; Fold -> "foldr" }
      how = \case { Strict _ -> "strict"; v -> show v }
      lazyRow p v m = [ maybe "" (show . coScore) (plCost p), show v, hmName m, show (plLine p), plFunction p, plWhere p, plText p ]
      count n xs = Map.toList (Map.fromListWith (+) [ ((k, c, h), 1 :: Int) | (need, k, c, h, _) <- xs, need `elem` n ])
  writeFile (out </> "t5-lazy.tsv") (unlines ("need\tkind\tclass\tscore\tverdict\tmodule\tline\tfunction\twhat\ttext" : [ intercalate "\t" (n : k : c : r) | (n, k, c, _, r) <- rows ]))
  forM_ [("C", ["c"]), ("all", ["c", "make", "other"])] $ \(title, n) -> putStrLn ("R28, " ++ title ++ ": " ++ intercalate "; " [ k ++ ", " ++ c ++ ", " ++ h ++ " " ++ show x | ((k, c, h), x) <- count n rows ])
  -- T5.Held: what a constructor, a list or an unknown function gets, and Haskell may never compute
  let heldRows = nub [ [need, heKind h, coClass (heCost h), if hePart h then "part" else "", hmName m, show (heLine h), heFunction h, heHolder h, heThrough h, coCause (heCost h), heText h]
                     | h <- held, let m = back Map.! heModule h, let (_, needed) = place m (heLine h)
                     , let need = if needed native && not (notForC (hmName m)) then "c" else if needed whole then "make" else "other" ]
  writeFile (out </> "t5-held.tsv") (unlines ("need\tkind\tclass\tpart\tmodule\tline\tfunction\tholder\tthrough\tcause\ttext" : map (intercalate "\t") heldRows))
  putStrLn ("held, C: " ++ intercalate "; " [ unwords k ++ " " ++ show n | (k, n) <- Map.toList (Map.fromListWith (+) [ ([k, c, p], 1 :: Int) | "c" : k : c : p : _ <- heldRows ]) ])
  -- T5.Cells: values that Firmiana computes at the start and that may read a cell then
  let readers = cellReaders [ Lazy.Fn (cxModules cx Map.! hmName m) n t ps b 0 | (cx, m, es) <- compiled, e <- es, TopFun n t ps b <- [emTop e] ]
  writeFile (out </> "t5-cells.tsv") (unlines ("module\tvalue\tthrough" : [ intercalate "\t" [m, n, unwords way] | (m, n, way) <- readers ]))
  putStrLn ("top level values that read a cell: " ++ show (Set.size (prLate proj)) ++ " made functions of () (" ++ unwords [ m ++ "." ++ n | (m, n) <- Set.toList (prLate proj) ] ++ "); " ++ show (length readers) ++ " others may")
  putStrLn ("refused for now, not UNMAPPED: " ++ intercalate ", " [ hmName m ++ " " ++ show (length (issues Unmapped [(m, o)])) | (m, o) <- later ])
  writeFile (out </> "t5-preview.txt") (unlines [ showIssue m i | k <- [Unmapped, Pending, Note], (i, m) <- issues k rest ])
  writeFile (out </> "t5-preview.tsv") (unlines ("kind\trule\tconstruct\tcount" :
    [ intercalate "\t" [show k, r, w, show n] | k <- [Unmapped, Pending, Note], ((r, w), n) <- tally (issues k rest) ]))
  writeFile (out </> "t5-preview-modules.tsv") (unlines ("module\tUNMAPPED\tPENDING" :
    [ intercalate "\t" [m, show n, show (fromMaybe 0 (lookup m (perModule Pending)))] | (m, n) <- perModule Unmapped ]))
  putStrLn (show (length rest) ++ " modules (" ++ show (length kernel) ++ " kernel modules left aside), " ++ show (sum (map (ouDecls . snd) rest)) ++ " declarations; "
    ++ show (length mapped) ++ " declarations fully mapped; " ++ show (length clean) ++ " modules without UNMAPPED or PENDING: " ++ unwords (map hmName clean))
  forM_ [Unmapped, Pending] $ \k -> do
    putStrLn (show k ++ ": " ++ show (length (issues k rest)))
    forM_ (take 25 (tally (issues k rest))) $ \((r, w), n) -> putStrLn ("  " ++ pad 7 (show n) ++ pad 5 r ++ w)
  where
    -- names are grouped by library, and MagicHash is one entry: what matters is how many rules are missing
    general (r, w) = case words w of
      "library" : _ : n : _ -> (r, "library " ++ library n)
      "address" : _ -> (r, "MagicHash: addresses, arrays and State#")
      "unboxed" : "tuple" : _ -> (r, "MagicHash: addresses, arrays and State#")
      "coerce" : _ -> (r, "coerce")
      _ | r == "A2" -> (r, "MagicHash: arithmetic")
      "constructor" : "without" : _ -> (r, "pattern synonym")
      "arithmetic" : _ -> (r, "arithmetic at other types than Int")
      _ | r == "R15", "String used as a list" `isPrefixOf` w -> (r, "String used as a list")
      _ | r == "R12" -> (r, unwords (take 1 (words w)) ++ " (Data.Map, Set or List)")
      _ -> (r, w)
    library n = case [ name | (prefix, name) <- libraries, prefix `isPrefixOf` n ] of
      name : _ -> name
      [] -> reverse (drop 1 (dropWhile (/= '.') (reverse n)))
    libraries =
      [ ("Text.PrettyPrint.ANSI", "ansi-wl-pprint (Doc)"), ("Data.ByteString", "bytestring"), ("Data.Binary", "binary")
      , ("Language.Haskell.TH", "template-haskell"), ("GHC.Internal.TH", "template-haskell"), ("GHC.Internal.Ptr", "Ptr, ForeignPtr, Addr#")
      , ("GHC.Internal.ForeignPtr", "Ptr, ForeignPtr, Addr#"), ("GHC.Internal.IORef", "IORef, MVar, ST, unsafePerformIO")
      , ("GHC.Internal.MVar", "IORef, MVar, ST, unsafePerformIO"), ("GHC.Internal.ST", "IORef, MVar, ST, unsafePerformIO")
      , ("GHC.Internal.IO.Unsafe", "IORef, MVar, ST, unsafePerformIO"), ("GHC.Internal.Data.IORef", "IORef, MVar, ST, unsafePerformIO")
      , ("System.Console", "terminal libraries"), ("System.Process", "process"), ("Snap", "snap (reactor)"), ("Network", "HTTP"), ("Codec", "zip") ]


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
  | "src/" `isPrefixOf` hmPath m = "(src/utils)"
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
      files k = length (filter ((> 0) . Map.findWithDefault 0 k . snd) counts)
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
