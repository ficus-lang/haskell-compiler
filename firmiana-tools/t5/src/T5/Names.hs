{-# LANGUAGE LambdaCase #-}
-- | R1: the spelling of names, and the name table (t5-names.tsv).
module T5.Names
  ( Table, Row(..), Cond(..), Place(..), loadTable, rowsFor, moduleFor, mangle, fieldName, topName, ruleOf, splitQual
  , defaultModules, overlayModules, exposedByDefault, defaultExposed, importAlias
  ) where

import Data.Char (isAlphaNum, isDigit, isUpper, toLower)
import Data.List (isPrefixOf)
import Data.Maybe (fromMaybe)
import qualified Data.Map.Strict as Map
import qualified Data.Set as Set

import T5.Front
import T5.Project


data Cond = Cond { coPlace :: Place, coType :: String }
  deriving (Show)

-- | Where the type is that a condition asks for.
data Place = Argument Int | Result | Exception
  deriving (Eq, Show)

data Row = Row { rowConds :: [Cond], rowFirmiana :: (String, String), rowShape :: String }
  deriving (Show)

-- | (kind, module, name)
type Table = Map.Map (String, String, String) [Row]


loadTable :: FilePath -> IO Table
loadTable path = do
  ls <- lines <$> readFile path
  Map.fromListWith (flip (++)) <$> sequence [ row n (fields l) | (n, l) <- zip [1 :: Int ..] ls, not (null l), take 1 l /= "#" ]
  where
    fields l = case break (== '\t') l of
      (a, _ : rest) -> a : fields rest
      (a, []) -> [a]
    row n = \case
      [kind, m, name, cond, firmiana, shape] -> pure ((kind, m, name), [Row (conds cond) (splitQual firmiana) shape])
      _ -> fail (path ++ ":" ++ show n ++ ": expected 6 tab separated fields")
    conds "-" = []
    conds s = map cond (splitOn ',' s)
    cond s = case break (== ':') s of
      ("res", _ : t) -> Cond Result t
      ('a' : 'r' : 'g' : d, _ : t) -> Cond (Argument (read d)) t
      ("exc", _ : t) -> Cond Exception t
      _ -> error (path ++ ": bad condition " ++ s)


splitOn :: Char -> String -> [String]
splitOn c s = case break (== c) s of
  (a, _ : rest) -> a : splitOn c rest
  (a, []) -> [a]


-- | "List.map" -> ("List", "map"); an unqualified name has home "".
splitQual :: String -> (String, String)
splitQual s = case break (== '.') (reverse s) of
  (n, _ : m) -> (reverse m, reverse n)
  (n, []) -> ("", reverse n)


rowsFor :: Table -> String -> NameRef -> [Row]
rowsFor t kind n = case nrMod n of
  Just m -> Map.findWithDefault [] (kind, m, nrOcc n) t
  Nothing -> []


-- | R1 with the addendum's prefixes, by source directory.
moduleFor :: HMod -> String
moduleFor m
  | "builder/" `isPrefixOf` hmPath m = "Builder." ++ hmName m
  | "terminal/" `isPrefixOf` hmPath m = "Terminal." ++ hmName m
  | otherwise = "Compiler." ++ hmName m


-- | `go'` -> `go_1`, `go''` -> `go_2`, `_x` -> `x_`, keywords get a `_`.
mangle :: String -> String
mangle s
  | not (null s), not (any (\c -> isAlphaNum c || c `elem` "_'") s) = "op" ++ concatMap symbol s
  | clean `Set.member` keywords = clean ++ "_"
  | otherwise = clean
  where
    primes = length (filter (== '\'') s)
    body = dropWhile (== '_') (filter (\c -> isAlphaNum c || c == '_') s)
    under = if "_" `isPrefixOf` s then "_" else ""
    -- `_DEBUG` is a value: `debug_`
    lower t = if null under then t else let (a, b) = span isUpper t in map toLower a ++ b
    clean = (if null body then "unused" else if any isDigit (take 1 body) then "n" ++ body else lower body) ++ under ++ (if primes > 0 then "_" ++ show primes else "")


-- | An operator of the project is a function with the symbols' names: `==>` -> `opEqEqGt`.
symbol :: Char -> String
symbol c = fromMaybe "Sym" (lookup c
  [ ('=', "Eq"), ('>', "Gt"), ('<', "Lt"), ('|', "Bar"), ('-', "Minus"), ('+', "Plus"), ('*', "Star"), ('/', "Slash"), ('!', "Bang"), ('?', "Ask")
  , ('#', "Hash"), ('$', "Dollar"), ('%', "Percent"), ('&', "And"), ('.', "Dot"), (':', "Colon"), ('^', "Hat"), ('~', "Tilde"), ('@', "At"), ('\\', "Back") ])


-- | R3 in the addendum's form: `_name` -> `name_`.
fieldName :: String -> String
fieldName = mangle


keywords :: Set.Set String
keywords = Set.fromList
  [ "if", "then", "else", "case", "of", "let", "in", "type", "module", "where", "import", "exposing", "as", "port", "alias"
  , "effect", "infix", "extern", "derive", "has" ]


-- | The Firmiana name of a top level value. Two Haskell names that end up equal are told apart by a further suffix.
topName :: Project -> String -> String -> String
topName p m n
  -- `main` is the program in Firmiana (T5.InIO.programMain: Main's, SelfMain's for T5-E1, PageMain's for PG-SMALL)
  | n == "main", m `notElem` ["Main", "SelfMain", "PageMain"] = "main_"
  | otherwise = Map.findWithDefault (mangle n) n (Map.fromList (go Set.empty plainFirst))
  where
    tops = Set.toList (Map.findWithDefault Set.empty m (prTops p))
    -- names that need no change keep their spelling
    plainFirst = [ t | t <- tops, mangle t == t ] ++ [ t | t <- tops, mangle t /= t ]
    go _ [] = []
    go used (t : ts) = let f = free used (mangle t) in (t, f) : go (Set.insert f used) ts
    free used f | f `Set.member` used = free used (f ++ "_1")
                | otherwise = f


-- | The rule that a library name without a row belongs to: it says nothing about this name. (R23: everything in IO, with the
-- types of foreign functions.)
ruleOf :: NameRef -> Maybe String
ruleOf n = case nrMod n of
  Nothing -> Nothing
  Just m
    | "Data.ByteString" `isPrefixOf` m && nrOcc n `elem` ["readFile", "writeFile", "hPut", "hPutBuilder"] -> now "R23"
    | has ["GHC.Internal.IORef", "GHC.Internal.Data.IORef", "GHC.Internal.MVar", "GHC.Internal.ST", "GHC.Internal.IO.Unsafe"] m -> Nothing
    | has ["GHC.Internal.IO", "GHC.Internal.Control.Exception", "GHC.Internal.Exception", "GHC.Internal.System", "System.", "GHC.Internal.Foreign.C.Types", "Data.Time"] m || nrOcc n `elem` ["IO", "error", "putStrLn", "putStr"] -> now "R23"
    | nrOcc n `elem` ["show", "shows", "showString", "showsPrec"] -> now "R16"
    | has ["Data.Map", "Data.Set", "Data.IntMap", "Data.IntSet"] m -> now "R12"
    | nrOcc n `elem` ["fmap", "<$>", "<$", "$>", "<&>", "<*>", "pure", "return", "*>", "<*", "liftA2", "liftA3", "liftM2", "liftM", "liftA"] -> now "R10"
    | nrOcc n `elem` [">>=", ">>", "=<<", ">=>", "<=<", "join"] -> now "R9"
    | nrOcc n `elem` ["mapM", "mapM_", "traverse", "traverse_", "forM", "forM_", "sequence", "sequence_", "sequenceA", "sequenceA_", "foldM", "when", "unless", "void", "zipWithM", "zipWithM_", "filterM"] -> now "R11"
    | has ["GHC.Internal.Word", "GHC.Internal.Int", "GHC.Internal.Bits", "GHC.Internal.Real", "GHC.Internal.Num", "GHC.Num", "GHC.Internal.Float", "GHC.Internal.Enum", "GHC.Internal.Numeric"] m -> now "R14"
    | has ["GHC.Internal.Unicode", "GHC.Internal.Char"] m || nrOcc n `elem` ["ord", "chr"] -> now "R15"
    | has ["Control.Monad.State", "Control.Monad.Trans.State"] m -> now "R22"
    | has ["GHC.Internal.Data.OldList", "GHC.Internal.List", "GHC.Internal.Data.Foldable", "GHC.Internal.Data.Maybe", "GHC.Internal.Data.Either"] m -> now "R12"
    | otherwise -> Nothing
  where
    has ps m = any (`isPrefixOf` m) ps
    now = Just


defaultModules :: Set.Set String
defaultModules = Set.fromList ["Basics", "List", "Maybe", "Result", "String", "Char", "Tuple", "Debug", "Platform", "Cmd", "Sub"]


-- | Modules that come with the compiler and are found without a file.
overlayModules :: Set.Set String
overlayModules = Set.fromList ("Bitwise64" : "Vector" : "Lazy" : [ t ++ w | t <- ["Word", "Int"], w <- ["8", "16", "32", "64"] ])


-- | What the default imports expose without a qualifier.
exposedByDefault :: Set.Set String
exposedByDefault = Set.fromList (words
  "Int Float Bool Order Never List Maybe Result String Char Program Cmd Sub True False LT EQ GT Just Nothing Ok Err \
  \max min compare not xor modBy remainderBy negate abs clamp sqrt logBase e degrees radians turns pi cos sin tan acos \
  \asin atan atan2 toPolar fromPolar isNaN isInfinite identity always never toFloat round floor ceiling truncate")


-- | Names of the default imports that can be written unqualified, by home module.
defaultExposed :: String -> String -> Bool
defaultExposed m n = case m of
  "Basics" -> True
  "List" -> n == "List"
  "Maybe" -> n `elem` ["Maybe", "Just", "Nothing"]
  "Result" -> n `elem` ["Result", "Ok", "Err"]
  "String" -> n == "String"
  "Char" -> n == "Char"
  _ -> False


-- | An alias that would shadow a default import gets the user's `M` prefix (`MResult`).
importAlias :: String -> String
importAlias a | a `Set.member` defaultModules = "M" ++ a
              | otherwise = a
