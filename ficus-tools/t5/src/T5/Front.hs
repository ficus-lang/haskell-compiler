{-# LANGUAGE LambdaCase #-}
-- | The front end: the GHC parser for the syntax, HIE files for names and types (design section 4).
module T5.Front
  ( HMod(..), Hie(..), Ident(..), NameRef(..), Ty(..), Pos
  , withFront, loadModule, listModules
  , posOf, identAt, typesAt, tyHead, tyArgs, splitFun, showTy
  ) where

import Control.Monad (filterM, forM, when)
import Control.Monad.IO.Class (liftIO)
import Data.Array (Array, bounds, listArray, (!), elems)
import Data.List (isPrefixOf, isSuffixOf, sort)
import qualified Data.ByteString as BS
import qualified Data.Map.Strict as Map
import qualified Data.Set as Set
import System.Directory (doesDirectoryExist, doesFileExist, listDirectory)
import System.FilePath ((</>), dropExtension, makeRelative)

import GHC (runGhc, getSessionDynFlags, getSession, setSessionDynFlags, parseDynamicFlags, getLogger)
import GHC.Data.FastString (mkFastString)
import GHC.Data.StringBuffer (hGetStringBuffer)
import GHC.Driver.Config.Parser (initParserOpts)
import GHC.Driver.Env (HscEnv)
import GHC.Driver.Errors.Types ()
import GHC.Driver.Pipeline (preprocess)
import GHC.Driver.Session (DynFlags)
import GHC.Hs
import GHC.Iface.Ext.Binary (readHieFile, hie_file_result)
import GHC.Iface.Ext.Types
import GHC.Iface.Type (IfaceTyCon(..), IfaceTyLit(..))
import GHC.Parser (parseModule)
import GHC.Parser.Lexer (ParseResult(..), initParserState, unP, getPsErrorMessages)
import GHC.Types.Name (Name, getOccName, isExternalName, nameModule, nameUnique, isWiredInName)
import GHC.Types.Name.Cache (NameCache, initNameCache)
import GHC.Types.Name.Occurrence (occNameString)
import GHC.Types.SrcLoc
import GHC.Types.Unique (getKey)
import GHC.Unit.Module (moduleName)
import GHC.Utils.Outputable (ppr, showSDocUnsafe)


-- | start line, start column, end line, end column
type Pos = (Int, Int, Int, Int)


data NameRef = NameRef
  { nrMod :: Maybe String   -- ^ defining module; Nothing for a local
  , nrOcc :: String
  , nrKey :: Int            -- ^ GHC's unique, meaningful for locals of one module
  }
  deriving (Eq, Ord, Show)


-- | A type read from the HIE file. Visible arguments only.
data Ty
  = TyCon NameRef [Ty]
  | TyVar NameRef
  | TyApp Ty [Ty]
  | TyFun Ty Ty
  | TyForall NameRef Ty
  | TyQual Ty Ty
  | TyLit String
  | TyOther
  deriving (Eq, Ord, Show)


data Ident = Ident
  { idName :: NameRef
  , idTy :: Maybe Ty
  }


data Hie = Hie
  { hieIds :: Map.Map Pos [Ident]
  , hieTys :: Map.Map Pos [Ty]
  , hieGiven :: Map.Map Pos [Ty]      -- ^ the class instances that the name there gets (`Eq ByteString`)
  }


data HMod = HMod
  { hmName :: String
  , hmPath :: FilePath
  , hmAst :: HsModule GhcPs
  , hmSource :: [String]
  , hmHie :: Hie
  }


-- | Every module below the source directories that has a HIE file: the modules of the compiler's cabal component.
listModules :: FilePath -> FilePath -> [FilePath] -> IO [(String, FilePath)]
listModules root hiedir dirs0 = do
  -- the small trees of the checks do not have all
  dirs <- filterM (doesDirectoryExist . (root </>)) dirs0
  fmap concat $ forM dirs $ \d -> do
    fs <- walk (root </> d)
    let mods = [ (toMod (makeRelative (root </> d) f), makeRelative root f) | f <- sort fs, ".hs" `isSuffixOf` f ]
    filterM (\(m, _) -> doesFileExist (hiedir </> map dotSlash m ++ ".hie")) mods
  where
    toMod = map (\c -> if c == '/' then '.' else c) . dropExtension
    walk p = do
      names <- listDirectory p
      fmap concat $ forM names $ \n -> do
        isDir <- doesDirectoryExist (p </> n)
        if isDir then walk (p </> n) else pure [p </> n]


dotSlash :: Char -> Char
dotSlash c = if c == '.' then '/' else c


-- | A GHC session that only preprocesses and parses. The working directory must be the compiler's root, so that the
-- paths in the parsed spans and in the HIE files agree.
withFront :: FilePath -> [String] -> ((HscEnv, NameCache) -> IO a) -> IO a
withFront libdir extraFlags act =
  runGhc (Just libdir) $ do
    df0 <- getSessionDynFlags
    logger <- getLogger
    (df1, _, _) <- parseDynamicFlags logger df0 (map noLoc extraFlags)
    setSessionDynFlags df1
    env <- getSession
    nc <- liftIO (initNameCache 'z' [])
    liftIO (act (env, nc))


loadModule :: FilePath -> (HscEnv, NameCache) -> (String, FilePath) -> IO HMod
loadModule hiedir (env, nc) (name, path) = do
  pre <- preprocess env path Nothing Nothing
  (dflags, file) <- case pre of
    Left e -> fail (path ++ ": preprocess failed: " ++ showSDocUnsafe (ppr e))
    Right r -> pure r
  ast <- parseFile dflags path file
  hie <- hie_file_result <$> readHieFile nc (hiedir </> map dotSlash name ++ ".hie")
  -- with types from another text, the rules choose wrongly and nothing says so
  now <- BS.readFile path
  when (hie_hs_src hie /= now) $ fail (path ++ ": its HIE file is of another version of the source: build the compiler again with -fwrite-ide-info")
  src <- readFile path
  pure (HMod name path ast (lines src) (indexHie hie))


parseFile :: DynFlags -> FilePath -> FilePath -> IO (HsModule GhcPs)
parseFile dflags path file = do
  buf <- hGetStringBuffer file
  let loc = mkRealSrcLoc (mkFastString path) 1 1
  case unP parseModule (initParserState (initParserOpts dflags) buf loc) of
    POk _ (L _ m) -> pure m
    PFailed st -> fail (path ++ ": " ++ showSDocUnsafe (ppr (getPsErrorMessages st)))



-- HIE INDEX


indexHie :: HieFile -> Hie
indexHie hf =
  Hie (Map.fromListWith (flip (++)) idents) (Map.fromListWith (flip (++)) types) (Map.fromListWith (flip (++)) given)
  where
    nodes = concatMap flatten (Map.elems (getAsts (hie_asts hf)))
    flatten n = n : concatMap flatten (nodeChildren n)
    infos n = Map.elems (getSourcedNodeInfo (sourcedNodeInfo n))
    tys = recover (hie_types hf)
    idents =
      [ (spanPos (nodeSpan n), [Ident (nameRef nm) (fmap (tys !) (identType d))])
      | n <- nodes, i <- infos n, (Right nm, d) <- Map.toList (nodeIdentifiers i)
      , not (any isEvidence (Set.toList (identInfo d)))
      ]
    types = [ (spanPos (nodeSpan n), map (tys !) (nodeType i)) | n <- nodes, i <- infos n, not (null (nodeType i)) ]
    given = [ (spanPos (nodeSpan n), [tys ! t]) | n <- nodes, i <- infos n, d <- Map.elems (nodeIdentifiers i), EvidenceVarUse `elem` Set.toList (identInfo d), Just t <- [identType d] ]
    isEvidence = \case
      EvidenceVarBind {} -> True
      EvidenceVarUse -> True
      _ -> False


recover :: Array TypeIndex HieTypeFlat -> Array TypeIndex Ty
recover arr = out
  where
    out = listArray (bounds arr) (map go (elems arr))
    visible (HieArgs as) = [ out ! i | (True, i) <- as ]
    go = \case
      HTyVarTy n -> TyVar (nameRef n)
      HAppTy f as -> case (out ! f, visible as) of
        (TyCon c xs, ys) -> TyCon c (xs ++ ys)
        (TyApp g xs, ys) -> TyApp g (xs ++ ys)
        (g, ys) -> TyApp g ys
      HTyConApp tc as -> case TyCon (nameRef (ifaceTyConName tc)) (visible as) of
        -- GHC's own name for `String -> String`, also where the source has nothing to do with `show`
        TyCon c [] | nrOcc c == "ShowS" -> let s = TyCon (NameRef (Just "GHC.Types") "List" 0) [TyCon (NameRef (Just "GHC.Types") "Char" 0) []] in TyFun s s
        t -> t
      HForAllTy ((n, _), _) t -> TyForall (nameRef n) (out ! t)
      HFunTy _ a b -> TyFun (out ! a) (out ! b)
      HQualTy c t -> TyQual (out ! c) (out ! t)
      HLitTy l -> TyLit (case l of
        IfaceNumTyLit n -> show n
        IfaceStrTyLit s -> show s
        IfaceCharTyLit c -> show c)
      HCastTy t -> out ! t
      HCoercionTy -> TyOther


nameRef :: Name -> NameRef
nameRef n = NameRef home (occNameString (getOccName n)) (fromIntegral (getKey (nameUnique n)))
  where
    home | isExternalName n || isWiredInName n = Just (moduleNameString (moduleName (nameModule n)))
         | otherwise = Nothing


spanPos :: RealSrcSpan -> Pos
spanPos s = (srcSpanStartLine s, srcSpanStartCol s, srcSpanEndLine s, srcSpanEndCol s)


posOf :: SrcSpan -> Pos
posOf = \case
  RealSrcSpan s _ -> spanPos s
  UnhelpfulSpan _ -> (0, 0, 0, 0)


-- | The name an occurrence resolves to. Several identifiers can share a span (a field and its constructor, a
-- derived instance); the one spelled like the source wins.
identAt :: Hie -> Pos -> String -> Maybe Ident
identAt h p occ =
  case [ i | i <- Map.findWithDefault [] p (hieIds h), nrOcc (idName i) == occ ] of
    i : _ -> Just i
    [] -> Nothing


typesAt :: Hie -> Pos -> [Ty]
typesAt h p = Map.findWithDefault [] p (hieTys h)


tyHead :: Ty -> Maybe NameRef
tyHead = \case
  TyCon c _ -> Just c
  TyForall _ t -> tyHead t
  TyQual _ t -> tyHead t
  TyApp f _ -> tyHead f
  _ -> Nothing


tyArgs :: Ty -> [Ty]
tyArgs = \case
  TyCon _ as -> as
  TyApp _ as -> as
  _ -> []


-- | Arguments and result of a function type, below foralls and contexts.
splitFun :: Ty -> ([Ty], Ty)
splitFun = \case
  TyForall _ t -> splitFun t
  TyQual _ t -> splitFun t
  TyFun a b -> let (as, r) = splitFun b in (a : as, r)
  t -> ([], t)


showTy :: Ty -> String
showTy = go (0 :: Int)
  where
    go d = \case
      TyCon c [] -> nrOcc c
      TyCon c [a] | nrOcc c `elem` ["List", "[]"] -> "[" ++ go 0 a ++ "]"
      TyCon c as | "(" `isPrefixOf` nrOcc c || "Tuple" `isPrefixOf` nrOcc c -> "(" ++ commas (map (go 0) as) ++ ")"
                 | otherwise -> par (d > 1) (unwords (nrOcc c : map (go 2) as))
      TyVar v -> nrOcc v
      TyApp f as -> par (d > 1) (unwords (go 2 f : map (go 2) as))
      TyFun a b -> par (d > 0) (go 1 a ++ " -> " ++ go 0 b)
      TyForall _ t -> go d t
      TyQual c t -> par (d > 0) (go 1 c ++ " => " ++ go 0 t)
      TyLit s -> s
      TyOther -> "?"
    par b s = if b then "(" ++ s ++ ")" else s
    commas = foldr1' (\a b -> a ++ ", " ++ b)
    foldr1' f = \case { [] -> ""; xs -> foldr1 f xs }
