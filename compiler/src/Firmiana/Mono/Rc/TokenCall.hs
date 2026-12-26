{-# OPTIONS_GHC -Wall #-}
{-# LANGUAGE PatternGuards #-}
module Firmiana.Mono.Rc.TokenCall
  ( tokenCallProgram
  , paramToken
  )
  where


-- Firmiana.Mono.Rc, REUSE-2 slice 2f: a reuse token goes to the callee that builds the node (docs/notes/REUSE-2.md, section 13).
--
-- `Dict.insertHelp` takes a node apart and `balance` rebuilds it: the pass over one function has a token and no constructor for it, or a
-- constructor and no token. This pass runs on the counted program. Where a branch frees its token (`MFreeTok`), or takes a cell apart
-- without making one a token, and calls a function that builds an object of that size class, the call becomes
--
--     MReuse token [] (MCall clone args)
--
-- where `clone` is a copy of the function with a token parameter (`mdToken`). In the copy the parameter goes to an application that has no
-- token yet, or to a further call of this kind, and is freed at the start of each other arm.
--
--   * Counts do not change. The token is a cell that nothing refers to (or empty), so it may be held during the evaluation of the
--     other arguments and passed on; on every path one `MReuse` or `MFreeTok` consumes it.
--   * Place: a call (in the copy: or an application) that is evaluated on every path and uses the token on every path, else the arms in
--     tail position, else a call that uses the token on some paths. What is conditional and not in tail position is not searched.
--   * The callee is not recursive (it is no part of a cycle of the call graph), has no captured variables and at most `sizeLimit` nodes. So
--     a loop never leaves its function, and the copies of copies end.
--   * One copy for each function and size class, at most `cloneLimit` for a program. An original that nothing calls afterwards goes.
--
-- `FIRMIANA_NO_REUSE_CALL=1` turns it off, and so does `FIRMIANA_NO_REUSE_TREES=1`, the switch of slice 2a that the identity gates use for all of
-- REUSE-2; `FIRMIANA_TOKEN_STATS=1` prints the copies.


import Control.Monad.State.Strict (State, gets, modify', runState)
import qualified Data.Graph as Graph
import qualified Data.Map.Strict as Map
import qualified Data.Set as Set
import System.Environment (lookupEnv)
import System.IO.Unsafe (unsafePerformIO)

import Firmiana.DevBuild (production)
import Firmiana.Mono.Free (captures)
import Firmiana.Mono.Ir
import Firmiana.Mono.Layout (objSizeClass)
import Firmiana.Mono.Reuse (appCell)
import Firmiana.Mono.ReuseTree (treesOn)

import Firmiana.Mono.Rc.Base (reuseOn, specOn)
import Firmiana.Mono.Rc.Mutate (descendRc)


tokenCallOn :: () -> Bool
tokenCallOn () =
  production () && tokenCallOnEnv


{-# NOINLINE tokenCallOnEnv #-}
tokenCallOnEnv :: Bool
tokenCallOnEnv = unsafePerformIO (fmap (/= Just "1") (lookupEnv "FIRMIANA_NO_REUSE_CALL"))


-- | the largest number of copies in a program
cloneLimit :: Int
cloneLimit = 256


-- | the largest function that is copied, in nodes of its counted body
sizeLimit :: Int
sizeLimit = 400


-- | the name of the token parameter
paramToken :: String
paramToken = "_tkp"


-- | a function with its token parameter placed (the calls that take a token still name the originals)
data Taker =
  Taker
    { tkAlways :: Bool                               -- the token is used on every path
    , tkBody :: MExpr
    }


data TS =
  TS
    { tsDefs :: Map.Map CloneId MDef                 -- the functions done so far
    , tsNext :: Int                                  -- the counter of the new tokens
    , tsTakers :: Map.Map (CloneId, Int) (Maybe Taker)
    , tsCount :: Int
    }


type T a = State TS a


-- | the program with the tokens passed on, and the lines of FIRMIANA_TOKEN_STATS
tokenCallProgram :: MProgram -> (MProgram, [String])
tokenCallProgram program
  | not (tokenCallOn () && treesOn () && reuseOn && specOn) = (program, [])
  | otherwise =
      let clones = mpClones program
          caps = captures clones
          comps = Graph.stronglyConnComp [ (d, mdClone d, maybe [] exprRefs (mdBody d)) | d <- clones ]
          single = Set.fromList [ mdClone d | Graph.AcyclicSCC d <- comps ]
          eligible d =
            mdKind d == Function && Set.member (mdClone d) single && Just (mdClone d) /= mpMain program && not (mdCapsOwned d)
              && null (Map.findWithDefault [] (mdClone d) caps) && maybe False (\b -> nodesUpTo sizeLimit b <= sizeLimit) (mdBody d)
          copied = Set.fromList [ mdClone d | d <- clones, eligible d ]
          step d
            | Just (mdClone d) == mpMain program = return ()
            | otherwise =
                do  body' <- case mdBody d of
                               Just b -> Just <$> ownTokens copied Map.empty b
                               Nothing -> return Nothing
                    modify' (\s -> s { tsDefs = Map.insert (mdClone d) d { mdBody = body' } (tsDefs s) })
          (_, st) = runState (mapM_ step (concatMap Graph.flattenSCC comps)) (TS Map.empty 0 Map.empty 0)
          done = [ Map.findWithDefault d (mdClone d) (tsDefs st) | d <- clones ]
          next = 1 + maximum (0 : [ n | d <- clones, let CloneId n = mdClone d ])
          (originals, made) = runState (mapM resolveDef done) (Made (tsTakers st) (tsDefs st) next Map.empty [])
          -- an original that was called only where its copy is called now
          copies = reverse (mdDone made)
          called = Set.fromList (concatMap (maybe [] exprRefs . mdBody) (originals ++ copies))
          rooted = Set.fromList (concat [ maybe [] (\c -> [c]) (mdLifted d) ++ maybe [] (\c -> [c]) (mdTwin d) ++ mdNeeds d | d <- clones ] ++ Map.elems (mpMembers program))
          origins = Set.fromList [ c | (c, _) <- Map.keys (mdIds made) ]
          gone d = Set.member (mdClone d) origins && not (Set.member (mdClone d) called) && not (Set.member (mdClone d) rooted)
          kept = filter (not . gone) originals
          line ((CloneId c, k), CloneId n) =
            "c" ++ show n ++ " = c" ++ show c ++ " " ++ maybe "?" mdName (Map.lookup (CloneId c) (tsDefs st)) ++ ", " ++ show k ++ " words, token used on "
              ++ (case Map.lookup (CloneId c, k) (tsTakers st) of { Just (Just t) | tkAlways t -> "every path"; _ -> "some paths" })
          summary = show (length copies) ++ " copies (limit " ++ show cloneLimit ++ "), " ++ show (length originals - length kept) ++ " originals gone"
      in if null copies then (program, [summary]) else (program { mpClones = kept ++ copies }, map line (Map.toList (mdIds made)) ++ [summary])


-- | the number of nodes; it stops counting above the limit
nodesUpTo :: Int -> MExpr -> Int
nodesUpTo limit = go 0
  where
    go n e = if n > limit then n else foldl go (n + 1) (children e)


-- THE TOKENS OF A BODY

-- | every token that is freed, and every cell that is freed without being one, given to a call where there is one. `scope`: the size
-- classes of the tokens
ownTokens :: Set.Set CloneId -> Map.Map String Int -> MExpr -> T MExpr
ownTokens copied scope e =
  case mNode e of
    MFreeTok t b | Just k <- Map.lookup t scope ->
      do  r <- place copied False t k b
          case r of
            Just (_, b') -> ownTokens copied scope b'
            Nothing -> (\b' -> e { mNode = MFreeTok t b' }) <$> ownTokens copied scope b
    MSpec s fcs bs (Just t) b ->
      (\b' -> e { mNode = MSpec s fcs bs (Just t) b' }) <$> ownTokens copied (maybe scope (\k -> Map.insert t k scope) (objSizeClass fcs)) b
    MSpec s fcs bs Nothing b | Just k <- objSizeClass fcs ->
      do  n <- gets tsNext
          let t = "_tk" ++ show n
          r <- place copied False t k b
          case r of
            Just (_, b') ->
              do  modify' (\st -> st { tsNext = tsNext st + 1 })
                  (\b2 -> e { mNode = MSpec s fcs bs (Just t) b2 }) <$> ownTokens copied (Map.insert t k scope) b'
            Nothing -> (\b' -> e { mNode = MSpec s fcs bs Nothing b' }) <$> ownTokens copied scope b
    node -> (\node' -> e { mNode = node' }) <$> descendRc (ownTokens copied scope) node


-- | the function as a taker of a token of size class `k`
takerOf :: Set.Set CloneId -> CloneId -> Int -> T (Maybe Taker)
takerOf copied c k
  | not (Set.member c copied) = return Nothing
  | otherwise =
      do  known <- gets (Map.lookup (c, k) . tsTakers)
          full <- gets ((>= cloneLimit) . tsCount)
          body <- gets (\s -> Map.lookup c (tsDefs s) >>= mdBody)
          case (known, body) of
            (Just r, _) -> return r
            (Nothing, Just b) | not full ->
              do  placed <- place copied True paramToken k b
                  let r = fmap (\(always, b') -> Taker always b') placed
                  modify' (\s -> s { tsTakers = Map.insert (c, k) r (tsTakers s), tsCount = tsCount s + maybe 0 (const 1) r })
                  return r
            _ -> return Nothing


-- | the body with the token `tok` of size class `k` consumed on every path, by a call or (`apps`) an application that has no token;
-- and whether it is used on every path. `Nothing`: no path uses it
place :: Set.Set CloneId -> Bool -> String -> Int -> MExpr -> T (Maybe (Bool, MExpr))
place copied apps tok k = top
  where
    top e =
      do  always <- search True e
          case always of
            Just e' -> return (Just (True, e'))
            Nothing ->
              do  arms <- tailArms e
                  case arms of
                    Just (True, _) -> return arms
                    _ ->
                      do  some <- search False e
                          return (case some of { Just e' -> Just (False, e'); Nothing -> arms })

    use e = MExpr (mRep e) (MReuse tok [] e)

    -- does the expression itself use the token, once its parts are evaluated?
    takes always e =
      case mNode e of
        MCall h args
          | MGlobal c <- mNode h ->
              do  arity <- gets (fmap (length . mdParams) . Map.lookup c . tsDefs)
                  taker <- if arity == Just (length args) then takerOf copied c k else return Nothing
                  return (maybe False (\t -> tkAlways t || not always) taker)
          | otherwise -> return (apps && (appCell e >>= objSizeClass) == Just k)
        _ -> return False

    -- the first use in evaluation order among what is evaluated on every path
    search :: Bool -> MExpr -> T (Maybe MExpr)
    search always e =
      let node n = e { mNode = n } in
      case mNode e of
        MCall h args ->
          do  r <- firstOf always args
              case r of
                Just args' -> return (Just (node (MCall h args')))
                Nothing -> do { ok <- takes always e; return (if ok then Just (use e) else Nothing) }
        MReuse t kept x | MCall h args <- mNode x -> fmap (\args' -> node (MReuse t kept x { mNode = MCall h args' })) <$> firstOf always args
        MLetVal n v b ->
          do  r <- search always v
              case r of
                Just v' -> return (Just (node (MLetVal n v' b)))
                Nothing -> fmap (node . MLetVal n v) <$> search always b
        MSeq a b ->
          do  r <- search always a
              case r of
                Just a' -> return (Just (node (MSeq a' b)))
                Nothing -> fmap (node . MSeq a) <$> search always b
        MIf ((c, b) : rest) f -> fmap (\c' -> node (MIf ((c', b) : rest) f)) <$> search always c
        MCase s bs -> fmap (\s' -> node (MCase s' bs)) <$> search always s
        MRecord fs -> fmap (\xs -> node (MRecord (zip (map fst fs) xs))) <$> firstOf always (map snd fs)
        MTuple xs -> fmap (node . MTuple) <$> firstOf always xs
        MList xs -> fmap (node . MList) <$> firstOf always xs
        MAccess r f i -> fmap (\r' -> node (MAccess r' f i)) <$> search always r
        MDup vs b -> fmap (node . MDup vs) <$> search always b
        MDrop vs b -> fmap (node . MDrop vs) <$> search always b
        MUnpack s c bs b -> fmap (node . MUnpack s c bs) <$> search always b
        MSpec s fcs bs mt b -> fmap (node . MSpec s fcs bs mt) <$> search always b
        MFreeTok t b -> fmap (node . MFreeTok t) <$> search always b
        _ -> return Nothing

    firstOf :: Bool -> [MExpr] -> T (Maybe [MExpr])
    firstOf _ [] = return Nothing
    firstOf always (x : xs) =
      do  r <- search always x
          case r of
            Just x' -> return (Just (x' : xs))
            Nothing -> fmap (x :) <$> firstOf always xs

    -- the arms in tail position, each by itself
    tailArms :: MExpr -> T (Maybe (Bool, MExpr))
    tailArms e =
      let node n = e { mNode = n }
          under f b = fmap (\(always, b') -> (always, node (f b'))) <$> tailArms b
      in
      case mNode e of
        MLetVal n v b -> under (MLetVal n v) b
        MSeq a b -> under (MSeq a) b
        MDup vs b -> under (MDup vs) b
        MDrop vs b -> under (MDrop vs) b
        MUnpack s c bs b -> under (MUnpack s c bs) b
        MSpec s fcs bs mt b -> under (MSpec s fcs bs mt) b
        MFreeTok t b -> under (MFreeTok t) b
        MIf bs f ->
          do  rs <- mapM (arm . snd) bs
              r <- arm f
              return (joined (r : rs) (node (MIf (zip (map fst bs) (map snd3 rs)) (snd3 r))))
        MCase s bs ->
          do  rs <- mapM (arm . snd) bs
              return (joined rs (node (MCase s (zip (map fst bs) (map snd3 rs)))))
        _ -> return Nothing

    joined rs e = if any fst3 rs then Just (all thd3 rs, e) else Nothing

    -- used, the arm, used on every path
    arm :: MExpr -> T (Bool, MExpr, Bool)
    arm b =
      do  r <- top b
          return (case r of { Just (always, b') -> (True, b', always); Nothing -> (False, freeAt tok b, False) })


fst3 :: (Bool, MExpr, Bool) -> Bool
fst3 (a, _, _) = a


snd3 :: (Bool, MExpr, Bool) -> MExpr
snd3 (_, b, _) = b


thd3 :: (Bool, MExpr, Bool) -> Bool
thd3 (_, _, c) = c


-- | the token freed at the start of an arm, after the specializations that open it (the C generator reads those as one chain)
freeAt :: String -> MExpr -> MExpr
freeAt tok e =
  case mNode e of
    MSpec s fcs bs mt b -> e { mNode = MSpec s fcs bs mt (freeAt tok b) }
    MDrop vs b | MSpec _ _ _ _ _ <- mNode b -> e { mNode = MDrop vs (freeAt tok b) }
    _ -> MExpr (mRep e) (MFreeTok tok e)


-- THE COPIES

data Made =
  Made
    { mdTakers :: Map.Map (CloneId, Int) (Maybe Taker)
    , mdOrigins :: Map.Map CloneId MDef
    , mdNextId :: Int
    , mdIds :: Map.Map (CloneId, Int) CloneId
    , mdDone :: [MDef]                               -- the last one first
    }


-- | the body with the copies in the calls that pass a token
resolveDef :: MDef -> State Made MDef
resolveDef d =
  case mdBody d of
    Just b -> do { b' <- resolve (maybe Map.empty (\(t, k) -> Map.singleton t k) (mdToken d)) b; return d { mdBody = Just b' } }
    Nothing -> return d


resolve :: Map.Map String Int -> MExpr -> State Made MExpr
resolve scope e =
  case mNode e of
    MSpec s fcs bs (Just t) b ->
      (\b' -> e { mNode = MSpec s fcs bs (Just t) b' }) <$> resolve (maybe scope (\k -> Map.insert t k scope) (objSizeClass fcs)) b
    MReuse t kept x | MCall h args <- mNode x, MGlobal c <- mNode h, Just k <- Map.lookup t scope ->
      do  args' <- mapM (resolve scope) args
          c' <- copyOf c k
          return e { mNode = MReuse t kept x { mNode = MCall h { mNode = MGlobal c' } args' } }
    node -> (\node' -> e { mNode = node' }) <$> descendRc (resolve scope) node


copyOf :: CloneId -> Int -> State Made CloneId
copyOf c k =
  do  known <- gets (Map.lookup (c, k) . mdIds)
      taker <- gets (\m -> Map.findWithDefault Nothing (c, k) (mdTakers m))
      origin <- gets (Map.lookup c . mdOrigins)
      case (known, taker, origin) of
        (Just c', _, _) -> return c'
        (Nothing, Just t, Just d) ->
          do  n <- gets mdNextId
              modify' (\m -> m { mdNextId = n + 1, mdIds = Map.insert (c, k) (CloneId n) (mdIds m) })
              d' <- resolveDef d { mdClone = CloneId n, mdBody = Just (tkBody t), mdToken = Just (paramToken, k), mdTwin = Nothing }
              modify' (\m -> m { mdDone = d' : mdDone m })
              return (CloneId n)
        _ -> return c                                -- cannot happen: `place` made the call from a taker. The checker refuses it
