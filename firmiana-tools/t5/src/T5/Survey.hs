{-# LANGUAGE LambdaCase #-}
-- | Survey mode: exact counts of the section 1 constructs per module, and the strongly connected components of the
-- call graph and of the tail call graph. Constructs are counted on the syntax tree; names by what they resolve to.
module T5.Survey (Counts, survey, columns, libraryNames, DoNode(..), doNodes, CallInfo(..), callGraph) where

import Data.Char (isAlpha)
import Data.Data (Data)
import Data.Foldable (toList)
import Data.Graph (SCC(..), stronglyConnComp)
import Data.List (isPrefixOf)
import Data.Maybe (isJust)
import qualified Data.Map.Strict as Map
import qualified Data.Set as Set

import GHC.Hs
import GHC.Types.Basic (Boxity(..))
import GHC.Types.Name.Occurrence (occNameString)
import GHC.Types.Name.Reader (RdrName, rdrNameOcc)
import GHC.Types.SrcLoc

import T5.Front
import T5.Generic
import T5.Project
import T5.Types


type Counts = Map.Map String Int


-- | (column, description), in the order of the design's table.
columns :: [String]
columns =
  [ "lines", "sigs", "data", "newtype", "synonym", "recordFields", "recordUpdate", "recordCon", "where", "guardedRhs", "patternGuard"
  , "case", "lambdaCase", "if", "multiWayIf", "let", "lambda", "listComp", "class", "instance", "derivEq", "derivOrd", "derivShow"
  , "derivOther", "context", "forall", "do", "doLet", "fmapOps", "apOps", "bindOps", "traverseFamily", "bang", "seqOps", "section"
  , "compose", "dollar", "primedNames", "divModOps", "tuple4", "unsafePerformIO", "IORef", "ST", "MVar", "forkIO", "STM", "exceptions"
  , "DataMap", "DataSet", "DataList", "DataIntMap", "DataArray", "ByteString", "State", "MagicHash", "inlinePragmas", "quasiQuote"
  , "splice", "infiniteList", "lazyPat", "viewPat", "asPat", "recordDotDot", "fixityDecl", "patternSynonym", "localFunction" ]


occR :: RdrName -> String
occR = occNameString . rdrNameOcc


survey :: HMod -> Counts
survey m =
  Map.insert "lines" (length (hmSource m)) $
  Map.insert "primedNames" (Set.size primed) $
  Map.fromListWith (+) (map (\k -> (k, 1)) events)
  where
    decls = hsmodDecls (hmAst m)
    hie = hmHie m
    events = foldTree q decls ++ concat [ ["sigs"] | L _ (SigD _ (TypeSig _ ns _)) <- decls, _ <- ns ]
    primed = Set.fromList [ n | n <- foldTree (on (\(r :: RdrName) -> [occR r])) decls, '\'' `elem` n, any isAlpha n ]

    q :: forall d. Data d => d -> [String]
    q x = concat
      [ on tycl x, on expr x, on pat x, on grhs x, on grhss x, on ty x, on inst x, on sig x, on deriv x
      , on splicePs x ]

    tycl :: TyClDecl GhcPs -> [String]
    tycl = \case
      DataDecl { tcdDataDefn = d } ->
        [ case dd_cons d of { NewTypeCon _ -> "newtype"; _ -> "data" } ]
        ++ [ "recordFields" | L _ c <- toList (dd_cons d), ConDeclH98 { con_args = RecCon (L _ fs) } <- [c], L _ f <- fs, _ <- cd_fld_names f ]
      SynDecl {} -> ["synonym"]
      ClassDecl {} -> ["class"]
      FamDecl {} -> ["family"]

    deriv :: HsDataDefn GhcPs -> [String]
    deriv d = [ case headName t of { "Eq" -> "derivEq"; "Ord" -> "derivOrd"; "Show" -> "derivShow"; _ -> "derivOther" } | t <- derivedClasses d ]
    headName t = case unLoc t of { HsTyVar _ _ n -> occR (unLoc n); HsParTy _ u -> headName u; _ -> "" }

    inst :: InstDecl GhcPs -> [String]
    inst = \case
      ClsInstD _ i -> ["instance", "instance " ++ instClass (unLoc (cid_poly_ty i))]
      _ -> ["instance"]
    instClass s = go (unLoc (sig_body s))
      where go = \case
              HsTyVar _ _ n -> occR (unLoc n)
              HsAppTy _ f _ -> go (unLoc f)
              HsQualTy _ _ b -> go (unLoc b)
              HsParTy _ b -> go (unLoc b)
              _ -> "?"

    sig :: Sig GhcPs -> [String]
    sig = \case
      InlineSig {} -> ["inlinePragmas"]
      SpecSig {} -> ["inlinePragmas"]
      SpecInstSig {} -> ["inlinePragmas"]
      FixSig {} -> ["fixityDecl"]
      PatSynSig {} -> ["patternSynonym"]
      _ -> []


    ty :: HsType GhcPs -> [String]
    ty = \case
      HsForAllTy {} -> ["forall"]
      HsQualTy {} -> ["context"]
      HsBangTy _ (HsSrcBang _ u s) _ -> [ "bang" | s == SrcStrict ] ++ [ "inlinePragmas" | u /= NoSrcUnpack ]
      HsTupleTy _ _ ts | length ts >= 4 -> ["tuple4"]
      _ -> []

    splicePs :: HsUntypedSplice GhcPs -> [String]
    splicePs = \case
      HsQuasiQuote _ n _ -> ["quasiQuote", "quasiQuote " ++ occR n]
      HsUntypedSpliceExpr {} -> ["splice"]

    grhs :: GRHS GhcPs (LHsExpr GhcPs) -> [String]
    grhs (GRHS _ gs _) = [ "guardedRhs" | not (null gs) ] ++ [ "patternGuard" | L _ BindStmt {} <- gs ]

    grhss :: GRHSs GhcPs (LHsExpr GhcPs) -> [String]
    grhss g = case grhssLocalBinds g of
      EmptyLocalBinds _ -> []
      bs -> "where" : localFuns bs

    localFuns bs = [ "localFunction" | HsValBinds _ (ValBinds _ binds _) <- [bs], L _ FunBind { fun_matches = mg } <- toList binds, isFunction mg ]

    pat :: Pat GhcPs -> [String]
    pat = \case
      BangPat {} -> ["bang"]
      LazyPat {} -> ["lazyPat"]
      ViewPat {} -> ["viewPat"]
      AsPat {} -> ["asPat"]
      TuplePat _ ps Boxed | length ps >= 4 -> ["tuple4"]
      LitPat _ l | primLit l -> ["MagicHash"]
      ConPat { pat_con = c } | hash (occR (unLoc c)) -> ["MagicHash"]
      ConPat { pat_args = RecCon (HsRecFields _ (Just _)) } -> ["recordDotDot"]
      _ -> []

    expr :: LHsExpr GhcPs -> [String]
    expr (L l e) = case e of
      HsVar _ n -> maybe [] (useOf . idName) (identAt hie (posOf (locA n)) (occR (unLoc n))) ++ [ "MagicHash" | hash (occR (unLoc n)) ]
      HsLit _ lit | primLit lit -> ["MagicHash"]
      HsCase {} -> ["case"]
      HsLam _ LamSingle _ -> ["lambda"]
      HsLam {} -> ["lambdaCase"]
      HsIf {} -> ["if"]
      HsMultiIf {} -> ["multiWayIf"]
      HsLet _ bs _ -> "let" : localFuns bs
      HsDo _ ListComp _ -> ["listComp"]
      HsDo _ _ (L _ ss) -> "do" : [ "doLet" | L _ LetStmt {} <- ss ]
      RecordUpd {} -> ["recordUpdate"]
      RecordCon { rcon_flds = fs } -> "recordCon" : [ "recordDotDot" | isJust (rec_dotdot fs) ]
      SectionL {} -> ["section"]
      SectionR {} -> ["section"]
      ExplicitTuple _ as Boxed | length as >= 4 -> ["tuple4"]
      ArithSeq _ _ From {} -> ["infiniteList"]
      ArithSeq _ _ FromThen {} -> ["infiniteList"]
      _ -> const [] l

    useOf :: NameRef -> [String]
    useOf n = case nrMod n of
      Nothing -> []
      Just home -> [ c | (c, p) <- nameClasses, p home (nrOcc n) ]




primLit :: HsLit GhcPs -> Bool
primLit = \case
  HsChar {} -> False
  HsString {} -> False
  HsInt {} -> False
  _ -> True


hash :: String -> Bool
hash s = not (null s) && last s == '#' && any isAlpha s


isFunction :: MatchGroup GhcPs (LHsExpr GhcPs) -> Bool
isFunction mg = case unLoc (mg_alts mg) of
  L _ (Match { m_pats = _ : _ }) : _ -> True
  _ -> False


-- | Classes of library names: home module (where GHC defines it, not where it is imported from) and name.
nameClasses :: [(String, String -> String -> Bool)]
nameClasses =
  [ ("fmapOps", \m n -> ghc m && n `elem` ["fmap", "<$>", "<$", "$>", "<&>"])
  , ("apOps", \m n -> ghc m && n `elem` ["<*>", "pure", "return", "*>", "<*", "liftA2", "liftA", "liftM", "ap"])
  , ("bindOps", \m n -> ghc m && n `elem` [">>=", ">>", "=<<", ">=>", "<=<", "join"])
  , ("traverseFamily", \m n -> ghc m && n `elem`
      [ "mapM", "mapM_", "traverse", "traverse_", "forM", "forM_", "for", "for_", "sequence", "sequence_", "sequenceA", "sequenceA_"
      , "foldM", "foldM_", "when", "unless", "zipWithM", "zipWithM_", "replicateM", "replicateM_", "filterM", "void", "forever"
      , "mapAccumL", "mapAccumR", "mapAndUnzipM" ] || "Data.Map" `isPrefixOf` m && n == "traverseWithKey")
  , ("seqOps", \m n -> ghc m && n `elem` ["seq", "$!", "<$!>"])
  , ("compose", \m n -> ghc m && n == ".")
  , ("dollar", \m n -> ghc m && n == "$")
  , ("divModOps", \m n -> ghc m && n `elem` ["div", "mod", "quot", "rem", "divMod", "quotRem"])
  , ("unsafePerformIO", \_ n -> n `elem` ["unsafePerformIO", "unsafeDupablePerformIO", "unsafeInterleaveIO"])
  , ("IORef", \m _ -> "GHC.Internal.IORef" `isPrefixOf` m || "GHC.Internal.Data.IORef" `isPrefixOf` m)
  , ("ST", \m _ -> any (`isPrefixOf` m) ["GHC.Internal.ST", "GHC.Internal.Control.Monad.ST", "Data.Array.ST", "Data.Array.Base", "Data.STRef"])
  , ("MVar", \m _ -> any (`isPrefixOf` m) ["GHC.Internal.MVar", "GHC.Internal.Control.Concurrent.MVar", "Control.Concurrent.MVar"])
  , ("forkIO", \_ n -> n `elem` ["forkIO", "forkOS", "forkFinally", "forkOn", "forkIOWithUnmask"])
  , ("STM", \m _ -> any (`isPrefixOf` m) ["GHC.Internal.Conc.Sync.STM", "Control.Concurrent.STM", "Control.Monad.STM"])
  , ("exceptions", \_ n -> n `elem`
      [ "catch", "try", "bracket", "bracket_", "bracketOnError", "finally", "handle", "throw", "throwIO", "evaluate", "onException"
      , "mask", "mask_", "uninterruptibleMask_", "ioError", "catches", "catchError" ])
  , ("DataMap", \m _ -> "Data.Map" `isPrefixOf` m)
  , ("DataSet", \m _ -> "Data.Set" `isPrefixOf` m)
  , ("DataIntMap", \m _ -> any (`isPrefixOf` m) ["Data.IntMap", "Data.IntSet"])
  , ("DataList", \m _ -> any (`isPrefixOf` m) ["GHC.Internal.Data.OldList", "GHC.Internal.List", "GHC.Internal.Data.List"])
  , ("DataArray", \m _ -> any (`isPrefixOf` m) ["GHC.Internal.Arr", "GHC.Arr", "Data.Array"])
  , ("ByteString", \m _ -> "Data.ByteString" `isPrefixOf` m)
  , ("State", \m _ -> any (`isPrefixOf` m) ["Control.Monad.Trans.State", "Control.Monad.State"])
  , ("infiniteList", \m n -> ghc m && n `elem` ["iterate", "repeat", "cycle"])
  ]
  where
    ghc m = any (`isPrefixOf` m) ["GHC.", "Data.Foldable", "Data.Traversable", "Control.Monad", "Data.Functor"]


-- | Every library name used by the module, with the number of uses: the work list for the name table.
libraryNames :: Project -> HMod -> Map.Map (String, String) Int
libraryNames proj m = Map.fromListWith (+) (foldTree (on var) (hsmodDecls (hmAst m)))
  where
    var :: GenLocated SrcSpanAnnN RdrName -> [((String, String), Int)]
    var n = case identAt (hmHie m) (posOf (locA n)) (occR (unLoc n)) of
      Just i | Just home <- nrMod (idName i), not (home `Set.member` prModules proj) -> [((home, nrOcc (idName i)), 1)]
      _ -> []



-- DO NODES


-- | A `do` block (list comprehensions excluded): the types HIE gives the node itself, and the computed type.
data DoNode = DoNode { dnPos :: Pos, dnDirect :: [Ty], dnType :: Maybe (Ty, MonadSource), dnStmts :: [Ty] }


doNodes :: Project -> HMod -> [DoNode]
doNodes proj m = foldTree (on f) (hsmodDecls (hmAst m))
  where
    f :: LHsExpr GhcPs -> [DoNode]
    f (L l e) = case e of
      HsDo _ ListComp _ -> []
      HsDo _ _ ss -> let p = posOf (locA l) in [DoNode p (typesAt (hmHie m) p) (doMonad proj (hmHie m) (unLoc ss))
        [ expand proj t | st <- unLoc ss, Just t <- [stmtType proj (hmHie m) st] ]]
      _ -> []



-- CALL GRAPH


data CallInfo = CallInfo
  { cgFunctions :: Int
  , cgSelf :: Int                -- ^ self recursive
  , cgSelfNames :: [String]      -- ^ their names; a local function's is `top/local`
  , cgGroups :: [[String]]       -- ^ mutual recursion, two or more functions
  , tcSelf :: Int                -- ^ self tail recursive
  , tcGroups :: [[String]]
  }


-- | Nodes are the top level bindings and the local function bindings. `do` blocks are opaque to the tail call
-- graph: a call in the last statement is inside a continuation after R9.
callGraph :: HMod -> CallInfo
callGraph m = CallInfo
  { cgFunctions = length nodes
  , cgSelf = selfs callE
  , cgSelfNames = [ names Map.! k | (k, _, rs) <- callE, k `elem` rs ]
  , cgGroups = groups callE
  , tcSelf = selfs tailE
  , tcGroups = groups tailE
  }
  where
    hie = hmHie m
    nodes = [ (NTop (hmName m) (occR (unLoc n)), occR (unLoc n), mg) | L _ (ValD _ FunBind { fun_id = n, fun_matches = mg }) <- hsmodDecls (hmAst m) ]
         ++ concat [ locals (occR (unLoc n)) mg | L _ (ValD _ FunBind { fun_id = n, fun_matches = mg }) <- hsmodDecls (hmAst m) ]

    locals top mg =
      [ (NLocal (nrKey (idName i)), top ++ "/" ++ occR (unLoc n), g)
      | FunBind { fun_id = n, fun_matches = g } <- foldTree (on (\(b :: HsBind GhcPs) -> [b])) mg, isFunction g
      , Just i <- [identAt hie (posOf (locA n)) (occR (unLoc n))] ]

    known = Set.fromList [ k | (k, _, _) <- nodes ]
    names = Map.fromList [ (k, n) | (k, n, _) <- nodes ]

    callE = [ (k, k, filter (`Set.member` known) (calls g)) | (k, _, g) <- nodes ]
    tailE = [ (k, k, filter (`Set.member` known) (tails g)) | (k, _, g) <- nodes ]
    selfs es = length [ () | (k, _, rs) <- es, k `elem` rs ]
    groups es = [ map (names Map.!) ks | CyclicSCC ks@(_ : _ : _) <- stronglyConnComp es ]

    ref :: LHsExpr GhcPs -> Maybe Node
    ref (L _ e) = case e of
      HsVar _ n -> do
        i <- identAt hie (posOf (locA n)) (occR (unLoc n))
        let r = idName i
        pure (maybe (NLocal (nrKey r)) (\h -> NTop h (nrOcc r)) (nrMod r))
      _ -> Nothing

    calls :: MatchGroup GhcPs (LHsExpr GhcPs) -> [Node]
    calls = foldTreeUntil (\x -> (on (toList . ref) x, isLocalFunction x))
    isLocalFunction x = case on (\(b :: HsBind GhcPs) -> [b]) x of
      [FunBind { fun_matches = g }] -> isFunction g
      _ -> False

    tails :: MatchGroup GhcPs (LHsExpr GhcPs) -> [Node]
    tails mg = concat [ tailRhs (m_grhss a) | L _ a <- unLoc (mg_alts mg) ]
    tailRhs g = concat [ tailX b | L _ (GRHS _ _ b) <- grhssGRHSs g ]
    tailX x@(L _ e) = case e of
      HsVar {} -> toList (ref x)
      HsApp _ f _ -> tailHead f
      HsAppType _ f _ -> tailHead f
      HsPar _ b -> tailX b
      HsLet _ _ b -> tailX b
      HsCase _ _ mg -> tails mg
      HsIf _ _ a b -> tailX a ++ tailX b
      HsMultiIf _ gs -> concat [ tailX b | L _ (GRHS _ _ b) <- gs ]
      OpApp _ a o b | isOp o ["$", "$!"] -> tailHead a
                    | isOp o ["&&", "||"] -> tailX b
                    | otherwise -> []
      _ -> []
    tailHead x@(L _ e) = case e of
      HsApp _ f _ -> tailHead f
      HsAppType _ f _ -> tailHead f
      HsPar _ b -> tailX b
      HsVar {} -> toList (ref x)
      -- `f a $ b $ c` is parsed left nested: the head is at the far left
      OpApp _ a o _ | isOp o ["$", "$!"] -> tailHead a
      _ -> []
    isOp (L _ o) ns = case o of { HsVar _ n -> occR (unLoc n) `elem` ns; _ -> False }


data Node = NTop String String | NLocal Int
  deriving (Eq, Ord)


