{-# OPTIONS_GHC -Wall #-}
{-# LANGUAGE PatternGuards #-}
module Firmiana.Mono.ListFuse
  ( listFuseProgram
  , listFuseStats
  )
  where


-- Ficcus ITER-e (docs/ITER-DESIGN.md sections 1 and 3, "rewrite table"): a chain of `List` calls whose intermediate lists are direct
-- arguments is one loop, without the lists. The fixed table, on the specializer's output (before Known):
--
--   consumer   `List.foldl g z L`, `List.sum L`, `List.product L`, `List.length L` (the last three as core writes them: `foldl g0 z0`)
--   stages     `List.map f L`, `List.filter p L`, any number, nested as direct arguments
--   source     `List.range a b`, or any other list expression
--
-- A chain is rewritten when it removes a list (at least one stage, or a range source) and every function the loop calls (`g`, each `f`
-- and `p`) is calm: in Inline's quiet set (`tQuiet`: no `Debug` kernel, no call of an unknown function, transitively) and, narrower,
-- unable to crash or to call a function it got as a value: its kernels are first order ones of `Basics`, `Bitwise`, `Char`, `String`,
-- `List`, `Tuple` and the sized types (not `String.map`, `List.sortWith`, ...; not `Vector`, `Lazy`, `Debug`), `==` only at types
-- without functions (Elm's crash 5), every function clone it names (called or passed) is calm, and it calls no top level value.
-- Elm runs `map` and `filter` from the right end of the list (`foldr`) before the consumer starts; the loop runs each element through
-- all stages first. Only calm functions make the two orders indistinguishable: nothing is printed, nothing crashes.
--
-- The chain `consumer .. (stage .. (stage .. source))` becomes a call of a new clone `listFuseLoop` whose arguments are the chain's
-- arguments in the order Elm evaluates them (`g`, `z`, the stage functions from the outside in, the source's arguments): the values are
-- computed as before, at the same place, in the same order. The loop is self tail recursive; Known specializes it on the known
-- functions like `List.foldl`. A program where no chain is rewritten is returned as it was (the C does not change).
-- `FIRMIANA_NO_LISTFUSE=1` switches the pass off.


import Control.Monad (forM)
import Control.Monad.State.Strict (State, get, put, runState)
import qualified Data.List as List
import qualified Data.Map.Strict as Map
import qualified Data.Set as Set
import System.Environment (lookupEnv)
import System.IO.Unsafe (unsafePerformIO)

import Firmiana.DevBuild (production)
import Firmiana.Mono.Class
import qualified Firmiana.Mono.Erase as Erase
import Firmiana.Mono.Fixed (shrinkTo)
import Firmiana.Mono.CapsOf (capturesOf)
import Firmiana.Mono.Inline (quietClones)
import Firmiana.Mono.Ir
import Firmiana.Mono.Spec.Types (classOfM)


listFuseOn :: () -> Bool
listFuseOn () =
  production () && listFuseOnEnv


{-# NOINLINE listFuseOnEnv #-}
listFuseOnEnv :: Bool
listFuseOnEnv = unsafePerformIO (fmap (/= Just "1") (lookupEnv "FIRMIANA_NO_LISTFUSE"))


-- | the program with the chains rewritten
listFuseProgram :: MProgram -> MProgram
listFuseProgram = fst . listFuseStats


-- | the same, with the number of chains rewritten
listFuseStats :: MProgram -> (MProgram, Int)
listFuseStats prog
  | not (listFuseOn ()) = (prog, 0)
  | otherwise =
      let clones = mpClones prog
          env = mkEnv prog
          next0 = 1 + maximum (0 : [ n | d <- clones, let CloneId n = mdClone d ])
          (clones', (_, new)) = runState (mapM (fuseDef env) clones) (next0, [])
      in if null new then (prog, 0) else (prog { mpClones = reverse new ++ clones' }, length new)


-- THE ROLES OF THE CORE CLONES


data Env =
  Env
    { eDefs :: Map.Map CloneId MDef
    , eFoldl :: Map.Map CloneId (Class, Class)            -- List.foldl: element and accumulator class
    , eMap :: Map.Map CloneId (Class, Class)              -- List.map: input and output element class
    , eFilter :: Map.Map CloneId Class                    -- List.filter: element class
    , eRange :: Set.Set CloneId                           -- List.range
    , eReduce :: Map.Map CloneId (CloneId, MExpr, MExpr)  -- List.sum/product/length: `foldl g0 z0` of their parameter
    , eCalm :: Set.Set CloneId                            -- the calm clones
    , eUnions :: Map.Map String UnionShape
    }


core :: String -> String
core n = "elm/core:List." ++ n


mkEnv :: MProgram -> Env
mkEnv prog =
  Env defs foldls maps filters ranges reduces (calmClones defs unions clones) unions
  where
    clones = mpClones prog
    unions = mpUnions prog
    defs = Map.fromList [ (mdClone d, d) | d <- clones ]
    enums = Erase.repsOf (Map.map usEnum unions) unions
    named n = [ d | d <- clones, mdName d == core n, mdKind d == Function ]
    keyClass p = case p of { ByClass c -> c; ByType t -> boxed (classOfM enums t); ByApp _ -> CRef; ByLayout _ -> CRef }
    boxed c = case c of { CStruct _ -> CRef; _ -> c }
    -- the element class from the pattern of foldl's own body (`case list of [] -> acc; x :: xs -> ...`)
    foldls = Map.fromList
      [ (mdClone d, (el, mdResult d))
      | d <- named "foldl", [_, _, (list, CRef)] <- [mdParams d], Just (MExpr _ (MCase (MExpr _ (MLocal l)) bs)) <- [mdBody d], l == list
      , el : _ <- [[ mpRep x | (MPat _ (PCons x _), _) <- bs ]] ]
    maps = Map.fromList [ (mdClone d, (keyClass a, keyClass b)) | d <- named "map", Key [a, b] <- [mdKey d], length (mdParams d) == 2 ]
    filters = Map.fromList [ (mdClone d, keyClass a) | d <- named "filter", Key [a] <- [mdKey d], length (mdParams d) == 2 ]
    ranges = Set.fromList [ mdClone d | d <- named "range", map snd (mdParams d) == [CI64, CI64], mdResult d == CRef ]
    -- T5-E3: only the clones that `closed` is asked about, from what they reach (the same entries as `captures clones`)
    caps = capturesOf clones [ c | n <- ["sum", "product", "length"], d <- named n, [_] <- [mdParams d]
                                 , Just (MExpr _ (MCall _ (MExpr _ (MGlobal c) : _))) <- [mdBody d] ]
    closed e = case mNode e of
      MGlobal c -> null (Map.findWithDefault [("", CRef)] c caps)
      MKernel _ _ -> True
      _ -> False
    reduces = Map.fromList
      [ (mdClone d, (fl, g0, z0))
      | n <- ["sum", "product", "length"], d <- named n, [(p, CRef)] <- [mdParams d]
      , Just (MExpr _ (MCall (MExpr _ (MGlobal fl)) [g0, z0@(MExpr _ (MLit _)), MExpr _ (MLocal p')])) <- [mdBody d], p' == p
      , Map.member fl foldls, closed g0 ]


-- CALM CLONES


-- | the greatest fixed point inside Inline's quiet set: clones whose body names only calm kernels and calm function clones and calls no
-- top level value
calmClones :: Map.Map CloneId MDef -> Map.Map String UnionShape -> [MDef] -> Set.Set CloneId
calmClones defs unions clones =
  -- T5-E2: Firmiana.Mono.Fixed: a body is read again only when a clone that it refers to has left the set (the same set as repeating the filter)
  shrinkTo (\c -> maybe [] exprRefs (Map.lookup c defs >>= mdBody)) (\s c -> maybe False (calmIn s) (Map.lookup c defs >>= mdBody)) (quietClones clones)
  where
    calmIn s e =
      (case mNode e of
         MKernel k key -> calmKernel unions k key
         MGlobal c | Just d <- Map.lookup c defs, mdKind d == Function -> Set.member c s
         MCall (MExpr _ (MGlobal c)) _ | Just d <- Map.lookup c defs, mdKind d == Value -> False
         MLam _ _ -> False
         _ -> True)
      && all (calmIn s) (children e)


-- | a kernel that prints nothing, never crashes and calls no function it gets
calmKernel :: Map.Map String UnionShape -> String -> Key -> Bool
calmKernel unions k (Key parts) =
  case List.stripPrefix "elm/core:" k of
    Just rest
      | (m, '.' : f) <- break (== '.') rest ->
          case m of
            _ | m `elem` ["Bitwise", "Char", "Tuple", "Sized"] -> True
            "Basics" | f `elem` ["eq", "neq"] -> all partOk parts
                     | otherwise -> True
            "String" -> f `notElem` ["map", "filter", "any", "all", "foldl", "foldr"]
            "List" -> f `notElem` ["map2", "map3", "map4", "map5", "sortBy", "sortWith"]
            _ -> False
    _ -> False
  where
    partOk p = case p of { ByType t -> noFunctions unions t; ByClass c -> c /= CRef; ByApp AStr -> True; ByApp (AList c) -> c /= CRef; ByLayout _ -> False }


-- | `==` at this type cannot meet a function (Elm's runtime error 5); a type that is not known here counts as one that can
noFunctions :: Map.Map String UnionShape -> MType -> Bool
noFunctions unions =
  go Set.empty
  where
    go seen t =
      case t of
        TyFun _ _ -> False
        TyUnit -> True
        TyRecord fs -> all (go seen . snd) fs
        TyTuple xs -> all (go seen) xs
        TyCon n args
          | n `elem` ["elm/core:Basics.Int", "elm/core:Basics.Float", "elm/core:Char.Char", "elm/core:String.String"] -> True
          | n == "elm/core:List.List" -> all (go seen) args
          | Set.member t seen -> True
          | Just u <- Map.lookup n unions ->
              let sub x = case x of
                    TyCon ('#' : i) [] | [(j, "")] <- reads i, j < length args -> args !! j
                    TyCon m xs -> TyCon m (map sub xs)
                    TyFun a b -> TyFun (sub a) (sub b)
                    TyRecord fs -> TyRecord [ (f, sub y) | (f, y) <- fs ]
                    TyTuple xs -> TyTuple (map sub xs)
                    TyUnit -> TyUnit
              in all (go (Set.insert t seen) . sub) (concat [ as | (_, _, as) <- usCtors u ])
          | otherwise -> False


-- | a function value whose calls are calm: a calm function clone, a calm kernel, a constructor, or a calm function clone given fewer
-- arguments than it takes (the arguments are values computed at the call, as before, also when bound by `let`)
calmFn :: Env -> MExpr -> Bool
calmFn env e =
  case mNode e of
    MGlobal c -> fnClone c 0
    MKernel k key -> calmKernel (eUnions env) k key
    MCtor _ _ _ -> True
    MCall (MExpr _ (MGlobal c)) args -> fnClone c (length args)
    -- a partial application as the specializer writes it: the given arguments bound by `let`, then the lifted clone
    MLetVal _ _ b -> calmFn env b
    _ -> False
  where
    fnClone c n =
      case Map.lookup c (eDefs env) of
        Just d -> mdKind d == Function && length (mdParams d) > n && Set.member c (eCalm env)
        Nothing -> False


-- CHAINS


data Stage
  = SMap MExpr Class Class          -- function, input and output element class
  | SFilter MExpr Class


data Source
  = SList MExpr
  | SRange MExpr MExpr


data Chain =
  Chain
    { cG :: MExpr
    , cZ :: MExpr
    , cElem :: Class          -- the consumer's element class
    , cAcc :: Class
    , cStages :: [Stage]      -- from the outside in
    , cSource :: Source
    }


-- | the chain whose consumer is this call, when the table rewrites it
chainOf :: Env -> MExpr -> Maybe Chain
chainOf env e =
  case mNode e of
    MCall (MExpr _ (MGlobal fl)) [g, z, src]
      | Just (el, acc) <- Map.lookup fl (eFoldl env), mRep e == acc, mRep z == acc -> build g z el acc src
    MCall (MExpr _ (MGlobal r)) [src]
      | Just (fl, g0, z0) <- Map.lookup r (eReduce env), Just (el, acc) <- Map.lookup fl (eFoldl env), mRep e == acc, mRep z0 == acc ->
          build g0 z0 el acc src
    _ -> Nothing
  where
    build g z el acc src =
      let (stages, source) = walk src
          sourceClass = case source of { SRange _ _ -> Just CI64; SList _ -> Nothing }
          fits = classesFit sourceClass (reverse stages) el
          removes = not (null stages) || (case source of { SRange _ _ -> True; _ -> False })
      in if removes && fits && calmFn env g && all (calmFn env . stageFn) stages
           then Just (Chain g z el acc stages source)
           else Nothing
    walk x =
      case mNode x of
        MCall (MExpr _ (MGlobal m)) [f, inner] | Just (a, b) <- Map.lookup m (eMap env), mRep x == CRef ->
          let (ss, s) = walk inner in (SMap f a b : ss, s)
        MCall (MExpr _ (MGlobal m)) [p, inner] | Just a <- Map.lookup m (eFilter env), mRep x == CRef ->
          let (ss, s) = walk inner in (SFilter p a : ss, s)
        MCall (MExpr _ (MGlobal m)) [lo, hi] | Set.member m (eRange env), mRep lo == CI64, mRep hi == CI64 -> ([], SRange lo hi)
        _ -> ([], SList x)
    -- the element classes agree along the chain (from the inside out)
    classesFit cur ss el =
      case ss of
        [] -> maybe True (== el) cur
        SMap _ a b : rest -> maybe True (== a) cur && classesFit (Just b) rest el
        SFilter _ a : rest -> maybe True (== a) cur && classesFit (Just a) rest el


stageFn :: Stage -> MExpr
stageFn s = case s of { SMap f _ _ -> f; SFilter p _ -> p }


-- REWRITING


type M = State (Int, [MDef])


fuseDef :: Env -> MDef -> M MDef
fuseDef env d =
  case mdBody d of
    Nothing -> return d
    Just b -> do { b' <- fuse env b; return d { mdBody = Just b' } }


fuse :: Env -> MExpr -> M MExpr
fuse env e0 =
  do  e <- mapChildrenM (fuse env) e0
      case chainOf env e of
        Nothing -> return e
        Just ch -> do { c <- loopClone ch; return (callWithLets (mRep e) c (loopArgs ch)) }


-- | the call of the loop, its arguments' `let`s (a partial application: `let _pa = v in clone`) and values that are not variables,
-- literals or functions bound before it in their order (so Known sees the functions themselves; Elm's order of evaluation is kept)
callWithLets :: Class -> CloneId -> [MExpr] -> MExpr
callWithLets rep c@(CloneId site) args =
  let (binds, args') = unzip (zipWith arg [0 :: Int ..] args)
  in foldr (\(v, x) b -> MExpr rep (MLetVal v x b)) (MExpr rep (MCall (MExpr CRef (MGlobal c)) args')) (concat binds)
  where
    arg i a
      | trivial a = ([], a)
      | MLetVal v x b <- mNode a = let (bs, b') = arg i b in ((v, x) : bs, b')
      | otherwise = let t = "_lf_t" ++ show site ++ "_" ++ show i in ([(t, a)], MExpr (mRep a) (MLocal t))
    trivial a = case mNode a of { MGlobal _ -> True; MKernel _ _ -> True; MCtor _ _ _ -> True; MLit _ -> True; MLocal _ -> True; _ -> False }


-- | the arguments of the loop at the call: the chain's values in Elm's order of evaluation
loopArgs :: Chain -> [MExpr]
loopArgs ch =
  [cG ch, cZ ch] ++ map stageFn (cStages ch) ++ (case cSource ch of { SList xs -> [xs]; SRange a b -> [a, b] })


intKey :: Key
intKey = Key [ByType (TyCon "elm/core:Basics.Int" [])]


-- | a new clone: `loop g acc f1 .. fn xs` (or `.. i hi`) runs each element through the stages (innermost first) into `g`
loopClone :: Chain -> M CloneId
loopClone ch =
  do  (next, new) <- get
      let self = CloneId next
          stages = cStages ch
          n = length stages
          fnName i = "_lf_f" ++ show i
          acc = cAcc ch
          loc c v = MExpr c (MLocal v)
          fnParams = [ (fnName i, CRef) | i <- [1 .. n] ]
          srcParams = case cSource ch of { SList _ -> [("_lf_xs", CRef)]; SRange _ _ -> [("_lf_i", CI64), ("_lf_hi", CI64)] }
          params = [("_lf_g", CRef), ("_lf_acc", acc)] ++ fnParams ++ srcParams
          call c f as = MExpr c (MCall f as)
          kernel k = MExpr CRef (MKernel k intKey)
          recur accE srcArgs = call acc (MExpr CRef (MGlobal self)) ([loc CRef "_lf_g", accE] ++ [ loc CRef v | (v, _) <- fnParams ] ++ srcArgs)
          -- after one element, with the new accumulator (a local or a literal: it may be named twice)
          continue accE =
            case cSource ch of
              SList _ -> recur accE [loc CRef "_lf_rest"]
              SRange _ _ ->
                MExpr acc (MIf [(call CEnum (kernel "elm/core:Basics.eq") [loc CI64 "_lf_i", loc CI64 "_lf_hi"], accE)]
                                (recur accE [call CI64 (kernel "elm/core:Basics.add") [loc CI64 "_lf_i", MExpr CI64 (MLit (LInt 1))], loc CI64 "_lf_hi"]))
          -- the stages from the inside out (their numbers count from the outside in, as the parameters)
          step :: [(Int, Stage)] -> MExpr -> MExpr
          step ss v =
            case ss of
              [] -> MExpr acc (MLetVal "_lf_a" (call acc (loc CRef "_lf_g") [v, loc acc "_lf_acc"]) (continue (loc acc "_lf_a")))
              (i, SMap _ _ b) : rest ->
                let y = "_lf_y" ++ show i
                in MExpr acc (MLetVal y (call b (loc CRef (fnName i)) [v]) (step rest (loc b y)))
              (i, SFilter _ _) : rest ->
                MExpr acc (MIf [(call CEnum (loc CRef (fnName i)) [v], step rest v)] (continue (loc acc "_lf_acc")))
          inner = reverse (zip [1 ..] stages)
          srcElem = case inner of { (_, SMap _ a _) : _ -> a; (_, SFilter _ a) : _ -> a; [] -> cElem ch }
          body =
            case cSource ch of
              SList _ ->
                MExpr acc (MCase (loc CRef "_lf_xs")
                  [ (MPat CRef PNil, loc acc "_lf_acc")
                  , (MPat CRef (PCons (MPat srcElem (PVar "_lf_x")) (MPat CRef (PVar "_lf_rest"))), step inner (loc srcElem "_lf_x")) ])
              SRange _ _ ->
                MExpr acc (MIf [(call CEnum (kernel "elm/core:Basics.le") [loc CI64 "_lf_i", loc CI64 "_lf_hi"], step inner (loc CI64 "_lf_i"))]
                                (loc acc "_lf_acc"))
          d = MDef { mdClone = self, mdName = "firmiana:ListFuse.listFuseLoop", mdKey = Key [], mdKind = Function, mdParams = params
                   , mdResult = acc, mdBody = Just body, mdInit = Nothing, mdNeeds = [], mdLifted = Nothing, mdVars = [], mdOwn = []
                   , mdTwin = Nothing, mdCapsOwned = False, mdToken = Nothing, mdResType = Nothing }
      put (next + 1, d : new)
      return self


mapChildrenM :: Monad m => (MExpr -> m MExpr) -> MExpr -> m MExpr
mapChildrenM f e =
  do  node <- case mNode e of
        MCall h as -> MCall <$> f h <*> mapM f as
        MLam ps b -> MLam ps <$> f b
        MIf bs el -> MIf <$> forM bs (\(c, b) -> (,) <$> f c <*> f b) <*> f el
        MLetVal n v b -> MLetVal n <$> f v <*> f b
        MSeq a b -> MSeq <$> f a <*> f b
        MCase s bs -> MCase <$> f s <*> forM bs (\(p, b) -> (,) p <$> f b)
        MAccess x n i -> (\x' -> MAccess x' n i) <$> f x
        MUpdate x fs -> MUpdate <$> f x <*> forM fs (\(n, v) -> (,) n <$> f v)
        MRecord fs -> MRecord <$> forM fs (\(n, v) -> (,) n <$> f v)
        MTuple xs -> MTuple <$> mapM f xs
        MList xs -> MList <$> mapM f xs
        MDup vs x -> MDup vs <$> f x
        MDrop vs x -> MDrop vs <$> f x
        MUnpack a c ps x -> MUnpack a c ps <$> f x
        MSpec a cs ps t x -> MSpec a cs ps t <$> f x
        MReuse t kept x -> MReuse t kept <$> f x
        MFreeTok t x -> MFreeTok t <$> f x
        MOwn x -> MOwn <$> f x
        other -> return other
      return e { mNode = node }
