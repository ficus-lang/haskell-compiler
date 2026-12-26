{-# OPTIONS_GHC -Wall #-}
{-# LANGUAGE PatternGuards #-}
module Firmiana.Mono.Rc.Mutate
  ( rcMutate
  , rcMutateS6
  , rcMutateSplit
  , rcMutateView
  , rcMutateUnpack
  , descendRc
  )
  where


-- Firmiana.Mono.Rc: the deliberate faults that test Firmiana.Mono.RcCheck.


import Control.Monad.State.Strict (State, get, put, runState)
import qualified Data.List as List
import Firmiana.Mono.Borrow
import Firmiana.Mono.Class
import Firmiana.Mono.Free
import Firmiana.Mono.Ir
import Firmiana.Mono.Kernel (kernelSig, applyOwnKernel, isTakeKernel)

import Firmiana.Mono.Rc.Base (leafRange)



-- FAULT INJECTION (the tests of the checker)

-- | the program with the n-th site removed: a program that the checker must reject, because everything the pass inserts is needed.
-- The sites, counting in order through the clones: every `MDup`, `MDrop` and `MUnpack`, and (S4) every drop specialization (the whole
-- `MSpec`: counts and token are gone), the token of an `MSpec` (the later `MReuse` and `MFreeTok` then name a token that does not exist),
-- every `MReuse` (the token is never used: the cell leaks) and every `MFreeTok`. With `reuseOnly` only the S4 sites are counted.
-- `Nothing` when there are not that many sites.
rcMutate :: Bool -> Int -> MProgram -> Maybe MProgram
rcMutate reuseOnly n program =
  let (clones', total) = runState (mapM mutDef (mpClones program)) 0
  in if total > n then Just program { mpClones = clones' } else Nothing
  where
    -- is this the site to remove? (a site of the other kind is not counted when `reuseOnly`)
    hit :: Bool -> State Int Bool
    hit s4 =
      if reuseOnly && not s4 then return False
      else do { k <- get; put (k + 1); return (k == n) }
    mutDef d =
      case mdBody d of
        Nothing -> return d
        Just b -> do { b' <- mut b; return d { mdBody = Just b' } }
    mut :: MExpr -> State Int MExpr
    mut e =
      case mNode e of
        MDup vs b -> site False (MDup vs) b e
        MDrop vs b -> site False (MDrop vs) b e
        MReuse t kept b -> do { h <- hit True; b' <- mut b; return (if h then b' else e { mNode = MReuse t kept b' }) }
        MFreeTok t b -> do { h <- hit True; b' <- mut b; return (if h then b' else e { mNode = MFreeTok t b' }) }
        MSpec s fcs bs mt b ->
          do  gone <- hit True
              noTok <- maybe (return False) (const (hit True)) mt
              b' <- mut b
              return (if gone then b' else e { mNode = MSpec s fcs bs (if noTok then Nothing else mt) b' })
        node -> do { node' <- mutNode node; return e { mNode = node' } }
    site s4 con b e =
      do  h <- hit s4
          b' <- mut b
          return (if h then b' else e { mNode = con b' })
    pair f x = do { x' <- mut x; return (f, x') }
    mutNode node =
      case node of
        MCall f as -> do { f' <- mut f; as' <- mapM mut as; return (MCall f' as') }
        MLam ps b -> do { b' <- mut b; return (MLam ps b') }
        MIf bs f -> do { bs' <- mapM (\(c, b) -> do { c' <- mut c; b' <- mut b; return (c', b') }) bs; f' <- mut f; return (MIf bs' f') }
        MLetVal v x b -> do { x' <- mut x; b' <- mut b; return (MLetVal v x' b') }
        MSeq a b -> do { a' <- mut a; b' <- mut b; return (MSeq a' b') }
        MCase sc bs -> do { sc' <- mut sc; bs' <- mapM (\(pt, b) -> do { b' <- mut b; return (pt, b') }) bs; return (MCase sc' bs') }
        MAccess r f i -> do { r' <- mut r; return (MAccess r' f i) }
        MUpdate r fs -> do { r' <- mut r; fs' <- mapM (\(f, x) -> pair f x) fs; return (MUpdate r' fs') }
        MRecord fs -> do { fs' <- mapM (\(f, x) -> pair f x) fs; return (MRecord fs') }
        MTuple xs -> MTuple <$> mapM mut xs
        MList xs -> MList <$> mapM mut xs
        MOwn b -> MOwn <$> mut b
        MUnpack s c bs b -> do { h <- hit False; b' <- mut b; return (if h then mNode b' else MUnpack s c bs b') }
        other -> return other


-- | S6 fault injection (`FIRMIANA_RC_MUTATE=sK`): the K-th S6 site is broken, and the checker must reject the program. The sites: a take
-- (its index becomes a literal that no update uses, so the placeholder could be seen) and an owning call (it becomes an ordinary call,
-- which does not consume the function value).
rcMutateS6 :: Int -> MProgram -> Maybe MProgram
rcMutateS6 n program =
  let (clones', total) = runState (mapM mutDef (mpClones program)) 0
  in if total > n then Just program { mpClones = clones' } else Nothing
  where
    hit :: State Int Bool
    hit = do { k <- get; put (k + 1); return (k == n) }
    mutDef d =
      case mdBody d of
        Nothing -> return d
        Just b -> do { b' <- mut b; return d { mdBody = Just b' } }
    mut :: MExpr -> State Int MExpr
    mut e =
      case mNode e of
        MCall h [i, a] | MKernel name _ <- mNode h, isTakeKernel name ->
          do  broken <- hit
              return (if broken then e { mNode = MCall h [i { mNode = MLit (LInt 4095) }, a] } else e)
        MCall h (f : rest) | MKernel name _ <- mNode h, name == applyOwnKernel ->
          do  broken <- hit
              rest' <- mapM mut rest
              return (if broken then e { mNode = MCall f rest' } else e { mNode = MCall h (f : rest') })
        node -> do { node' <- kids node; return e { mNode = node' } }
    kids node =
      case node of
        MCall f as -> do { f' <- mut f; as' <- mapM mut as; return (MCall f' as') }
        MIf bs f -> do { bs' <- mapM (\(c, b) -> do { c' <- mut c; b' <- mut b; return (c', b') }) bs; f' <- mut f; return (MIf bs' f') }
        MLetVal v x b -> do { x' <- mut x; b' <- mut b; return (MLetVal v x' b') }
        MSeq a b -> do { a' <- mut a; b' <- mut b; return (MSeq a' b') }
        MCase sc bs -> do { sc' <- mut sc; bs' <- mapM (\(pt, b) -> do { b' <- mut b; return (pt, b') }) bs; return (MCase sc' bs') }
        MAccess r f i -> do { r' <- mut r; return (MAccess r' f i) }
        MRecord fs -> do { fs' <- mapM (\(f, x) -> do { x' <- mut x; return (f, x') }) fs; return (MRecord fs') }
        MTuple xs -> MTuple <$> mapM mut xs
        MList xs -> MList <$> mapM mut xs
        MDup vs b -> MDup vs <$> mut b
        MDrop vs b -> MDrop vs <$> mut b
        MOwn b -> MOwn <$> mut b
        MUnpack sv c bs b -> MUnpack sv c bs <$> mut b
        MSpec sv fcs bs mt b -> MSpec sv fcs bs mt <$> mut b
        MReuse t kept b -> MReuse t kept <$> mut b
        MFreeTok t b -> MFreeTok t <$> mut b
        other -> return other


-- | E1p fault injection (`FIRMIANA_RC_MUTATE=pK`): the K-th fault at a split site (an `MUnpack` of a split: its case binds `_sp` variables),
-- which the checker must reject. Per site, in this order:
--   1. a field dropped twice: the first variable that takes leaves is dropped at the start of the unpack's body (and still used there);
--   2. the drop of an unused field skipped: a reference field the split does not bind is taken by a variable nothing uses (a leak);
--      only where the struct has such a field;
--   3. a field moved and also read: the body first reads a reference field of the struct itself, which the unpack has consumed.
rcMutateSplit :: Int -> MProgram -> Maybe MProgram
rcMutateSplit n program =
  let (clones', total) = runState (mapM mutDef (mpClones program)) 0
  in if total > n then Just program { mpClones = clones' } else Nothing
  where
    hit :: State Int Bool
    hit = do { k <- get; put (k + 1); return (k == n) }
    mutDef d =
      case mdBody d of
        Nothing -> return d
        Just b -> do { b' <- mut b; return d { mdBody = Just b' } }
    isSplit fs = not (null fs) && all (\(_, v, _) -> "_sp" `List.isPrefixOf` v) fs
    mut :: MExpr -> State Int MExpr
    mut e =
      case mNode e of
        MCase sc [(p@(MPat pc (PRecord fs)), MExpr bc (MUnpack s c@(CStruct cfs) bs b))] | isSplit fs ->
          do  b1 <- mut b
              let refFields = [ (i, fc) | (i, fc) <- zip [0 :: Int ..] cfs, refClass fc ]
                  unbound = [ (i, fc) | (i, fc) <- refFields, i `notElem` [ j | (j, _, _) <- fs ] ]
              m1 <- case bs of { (v, vc, _) : _ -> fmap (\h -> if h then Just (bs, fs, MExpr bc (MDrop [(v, vc)] b1)) else Nothing) hit; [] -> return Nothing }
              m2 <- case unbound of
                      (i, fc) : _ -> fmap (\h -> if h then Just (bs ++ [("_spmut", fc, leafRange cfs i)], fs ++ [(i, "_spmut", fc)], b1) else Nothing) hit
                      [] -> return Nothing
              m3 <- case refFields of
                      (i, fc) : _ ->
                        fmap (\h -> if h then Just (bs, fs, MExpr bc (MLetVal "_spmut" (MExpr fc (MOwn (MExpr fc (MAccess (MExpr c (MLocal s)) "f" i))))
                                                                     (MExpr bc (MDrop [("_spmut", fc)] b1))))
                                    else Nothing) hit
                      [] -> return Nothing
              let (bs', fs', b') = case (m1, m2, m3) of
                    (Just r, _, _) -> r
                    (_, Just r, _) -> r
                    (_, _, Just r) -> r
                    _ -> (bs, fs, b1)
              sc' <- mut sc
              return e { mNode = MCase sc' [(p { mpNode = PRecord fs', mpRep = pc }, MExpr bc (MUnpack s c bs' b'))] }
        node -> do { node' <- kids node; return e { mNode = node' } }
    kids node =
      case node of
        MCall f as -> do { f' <- mut f; as' <- mapM mut as; return (MCall f' as') }
        MIf bs f -> do { bs' <- mapM (\(c, b) -> do { c' <- mut c; b' <- mut b; return (c', b') }) bs; f' <- mut f; return (MIf bs' f') }
        MLetVal v x b -> do { x' <- mut x; b' <- mut b; return (MLetVal v x' b') }
        MSeq a b -> do { a' <- mut a; b' <- mut b; return (MSeq a' b') }
        MCase sc bs -> do { sc' <- mut sc; bs' <- mapM (\(pt, b) -> do { b' <- mut b; return (pt, b') }) bs; return (MCase sc' bs') }
        MAccess r f i -> do { r' <- mut r; return (MAccess r' f i) }
        MRecord fs -> do { fs' <- mapM (\(f, x) -> do { x' <- mut x; return (f, x') }) fs; return (MRecord fs') }
        MTuple xs -> MTuple <$> mapM mut xs
        MList xs -> MList <$> mapM mut xs
        MDup vs b -> MDup vs <$> mut b
        MDrop vs b -> MDrop vs <$> mut b
        MOwn b -> MOwn <$> mut b
        MUnpack sv c bs b -> MUnpack sv c bs <$> mut b
        MSpec sv fcs bs mt b -> MSpec sv fcs bs mt <$> mut b
        MReuse t kept b -> MReuse t kept <$> mut b
        MFreeTok t b -> MFreeTok t <$> mut b
        other -> return other


-- | R2b 2, fault injection (`FIRMIANA_RC_MUTATE=vK`): the K-th count that keeps the root of a borrowed view alive across an owned argument
-- of the same call is removed. The site: `let r = call in drop [.., n, ..] r`, where `n` is the root of a view the call borrows (the head
-- of a call of a function value; an argument of a kernel at a letter other than `o`), and an owned argument of the call dups `n` (the
-- `liveBase` dup of `callArgs`). The fault removes that dup and the drop of `n` after the call: the counts still balance, but the owned
-- argument now takes the last count of `n` before the call reads the view (a use after free). The checker must reject it.
rcMutateView :: Int -> MProgram -> Maybe MProgram
rcMutateView n program =
  let (clones', total) = runState (mapM mutDef (mpClones program)) 0
  in if total > n then Just program { mpClones = clones' } else Nothing
  where
    hit :: State Int Bool
    hit = do { k <- get; put (k + 1); return (k == n) }
    mutDef d =
      case mdBody d of
        Nothing -> return d
        Just b -> do { b' <- mut b; return d { mdBody = Just b' } }
    mut :: MExpr -> State Int MExpr
    mut e =
      case mNode e of
        MLetVal r (MExpr vc (MCall h args)) (MExpr bc (MDrop drops body@(MExpr _ (MLocal r')))) | r == r' ->
          do  args' <- mapM mut args
              let (roots, ownedIx) = guarded h args'
              let go [] as ds = return (as, ds)
                  go (x : xs) as ds
                    | x `elem` map fst ds, Just (i, a') <- firstDup x [ (i, a) | (i, a) <- zip [0 :: Int ..] as, i `elem` ownedIx ] =
                        do  broken <- hit
                            if broken
                              then return ([ if j == i then a' else a | (j, a) <- zip [0 ..] as ], deleteFirst x ds)
                              else go xs as ds
                    | otherwise = go xs as ds
              (args2, drops2) <- go (List.nub roots) args' drops
              let call = MExpr vc (MCall h args2)
              return e { mNode = MLetVal r call (if null drops2 then body else MExpr bc (MDrop drops2 body)) }
        node -> do { node' <- descendRc mut node; return e { mNode = node' } }
    -- the roots of the views the call borrows, and the positions of its owned arguments
    guarded h args =
      case mNode h of
        MKernel name key
          | name == applyOwnKernel -> ([], [])
          | Just sig <- kernelSig name key, length sig == length args ->
              ( [ x | (l, a) <- zip sig args, l /= 'o', refClass (mRep a), Just x <- [viewRoot a] ]
              , [ i | (i, l, a) <- zip3 [0 ..] sig args, l == 'o' || not (refClass (mRep a)) ] )
          | otherwise -> ([], [])
        MLocal _ -> (maybe [] pure (viewRoot h), [0 .. length args - 1])
        MAccess _ _ _ -> (maybe [] pure (viewRoot h), [0 .. length args - 1])
        _ -> ([], [])
    firstDup x cands =
      case [ (i, a') | (i, a) <- cands, let (a', found) = removeDup x a, found ] of
        r : _ -> Just r
        [] -> Nothing
    deleteFirst x ds = case break ((== x) . fst) ds of { (pre, _ : post) -> pre ++ post; _ -> ds }
    removeDup :: String -> MExpr -> (MExpr, Bool)
    removeDup x e0 = runState (rm e0) False
      where
        rm :: MExpr -> State Bool MExpr
        rm e =
          do  done <- get
              if done then return e else
                case mNode e of
                  MDup vs b | x `elem` map fst vs ->
                    do  put True
                        let vs' = deleteFirst x vs
                        return (if null vs' then b else e { mNode = MDup vs' b })
                  node -> do { node' <- descendRc rm node; return e { mNode = node' } }


-- | R2b 3, fault injection (`FIRMIANA_RC_MUTATE=uK`): at the K-th `MUnpack` that binds two variables of the same class, their leaf ranges
-- are swapped. The counts are the same, but each variable takes the leaves of the other's field (wrong values, or a leaf dropped while a
-- variable still reads it). The checker must reject it.
rcMutateUnpack :: Int -> MProgram -> Maybe MProgram
rcMutateUnpack n program =
  let (clones', total) = runState (mapM mutDef (mpClones program)) 0
  in if total > n then Just program { mpClones = clones' } else Nothing
  where
    hit :: State Int Bool
    hit = do { k <- get; put (k + 1); return (k == n) }
    mutDef d =
      case mdBody d of
        Nothing -> return d
        Just b -> do { b' <- mut b; return d { mdBody = Just b' } }
    mut :: MExpr -> State Int MExpr
    mut e =
      case mNode e of
        MUnpack s c bs b ->
          do  b' <- mut b
              case [ (i, j) | (i, (_, ci, xi)) <- zip [0 :: Int ..] bs, (j, (_, cj, xj)) <- zip [0 ..] bs, i < j, ci == cj, xi /= xj ] of
                (i, j) : _ ->
                  do  broken <- hit
                      let ix k = let (_, _, x) = bs !! k in x
                          swap k (v, vc, x) = if k == i then (v, vc, ix j) else if k == j then (v, vc, ix i) else (v, vc, x)
                      return e { mNode = MUnpack s c (if broken then zipWith swap [0 ..] bs else bs) b' }
                [] -> return e { mNode = MUnpack s c bs b' }
        node -> do { node' <- descendRc mut node; return e { mNode = node' } }


-- | the sub-expressions of a node (the Rc nodes included) replaced
descendRc :: Applicative f => (MExpr -> f MExpr) -> MNode -> f MNode
descendRc go node =
  case node of
    MCall f as -> MCall <$> go f <*> traverse go as
    MLam ps b -> MLam ps <$> go b
    MIf bs f -> MIf <$> traverse (\(c, b) -> (,) <$> go c <*> go b) bs <*> go f
    MLetVal v x b -> MLetVal v <$> go x <*> go b
    MSeq a b -> MSeq <$> go a <*> go b
    MCase sc bs -> MCase <$> go sc <*> traverse (\(p, b) -> (,) p <$> go b) bs
    MAccess r f i -> (\r' -> MAccess r' f i) <$> go r
    MUpdate r fs -> MUpdate <$> go r <*> traverse (\(f, x) -> (,) f <$> go x) fs
    MRecord fs -> MRecord <$> traverse (\(f, x) -> (,) f <$> go x) fs
    MTuple xs -> MTuple <$> traverse go xs
    MList xs -> MList <$> traverse go xs
    MDup vs b -> MDup vs <$> go b
    MDrop vs b -> MDrop vs <$> go b
    MUnpack s c bs b -> MUnpack s c bs <$> go b
    MSpec s fcs bs mt b -> MSpec s fcs bs mt <$> go b
    MReuse t kept b -> MReuse t kept <$> go b
    MFreeTok t b -> MFreeTok t <$> go b
    MOwn b -> MOwn <$> go b
    other -> pure other
