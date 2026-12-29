{-# OPTIONS_GHC -Wall #-}
{-# LANGUAGE PatternGuards #-}
module Firmiana.Mono.Rc.Owners
  ( Around
  , Owners
  , ownersOf
  , aroundBody
  , ownerLives
  , usedNext
  , namesUsed
  , inTurn
  , descendOwners
  )
  where


-- A walk over a program after the Rc pass that knows, at each expression, what holds each variable and which names are used afterwards. The
-- fault injections need it (Firmiana.Mono.Rc.MutateGrow, MutateSplit): a variable that has lost its count can still be read when it is a
-- pattern variable whose owner is alive (RcCheck.isReadable), so such a read is no fault.


import qualified Data.Map.Strict as Map
import qualified Data.Set as Set
import Firmiana.Mono.Class
import Firmiana.Mono.Free (captures, patBinders)
import Firmiana.Mono.Ir
import Firmiana.Mono.Kernel (kernelSig)
import Firmiana.Mono.Rc.Mutate (descendRc)


-- | what keeps a local variable readable: its own count alone, or (a view) something else: the variable that it looks into, or
-- `Nothing` when that lives through the whole function (a borrowed parameter or capture, a constant)
data Holder
  = Counted
  | Looks (Maybe String)


-- | at an expression: what holds each variable, and the names used by what runs after the expression
data Around =
  Around
    { arHolders :: Map.Map String Holder
    , arAfter :: Set.Set String
    }


-- | what the walk asks of the program
data Owners =
  Owners
    { owCaptures :: Map.Map CloneId [(String, Class)]
    , owValues :: Set.Set CloneId
    , owFunctions :: Map.Map CloneId MDef
    }


ownersOf :: MProgram -> Owners
ownersOf program =
  Owners
    { owCaptures = captures (mpClones program)
    , owValues = Set.fromList [ mdClone d | d <- mpClones program, mdKind d == Value ]
    , owFunctions = Map.fromList [ (mdClone d, d) | d <- mpClones program, mdKind d == Function ]
    }


-- | around the body of a clone
aroundBody :: Owners -> MDef -> Around
aroundBody ow d =
  Around (Map.fromList (params ++ captured)) Set.empty
  where
    params = [ (v, if o == Owned then Counted else Looks Nothing) | ((v, _), o) <- zip (mdParams d) (paramOwns d) ]
    captured = [ (v, if mdCapsOwned d then Counted else Looks Nothing) | (v, _) <- Map.findWithDefault [] (mdClone d) (owCaptures ow) ]


-- | is this variable a view whose owner is alive after the expression? It can then be read without a count of its own
ownerLives :: Around -> String -> Bool
ownerLives ar v =
  case Map.lookup v (arHolders ar) of
    Just (Looks root) -> maybe True (aliveAfter ar) root
    _ -> False


aliveAfter :: Around -> String -> Bool
aliveAfter ar v =
  Set.member v (arAfter ar) || ownerLives ar v


-- | the same place, with these names used next
usedNext :: Set.Set String -> Around -> Around
usedNext names ar =
  ar { arAfter = Set.union (arAfter ar) names }


-- | the local names that an expression uses, those of its dups and drops included
namesUsed :: Owners -> MExpr -> Set.Set String
namesUsed ow = go
  where
    go e =
      case mNode e of
        MLocal v -> Set.singleton v
        MGlobal c -> Set.fromList (map fst (Map.findWithDefault [] c (owCaptures ow)))
        MDup vs b -> Set.union (Set.fromList (map fst vs)) (go b)
        MDrop vs b -> Set.union (Set.fromList (map fst vs)) (go b)
        MSpec v _ _ _ b -> Set.insert v (go b)
        MUnpack v _ _ b -> Set.insert v (go b)
        _ -> Set.unions (map go (children e))


-- | parts evaluated in order. As in RcCheck, of the earlier ones only the borrowed are read again when all are there (`borrowed`); `more`
-- is what is read then besides
inTurn :: Applicative f => Owners -> (Around -> MExpr -> f MExpr) -> Around -> [Bool] -> Set.Set String -> [MExpr] -> f [MExpr]
inTurn ow go ar borrowed more xs =
  sequenceA [ go (usedNext (Set.unions (more : [ namesUsed ow y | (j, y, b) <- parts, j > i || (j < i && b && named y) ])) ar) x | (i, x, _) <- parts ]
  where
    parts = zip3 [0 :: Int ..] xs (borrowed ++ repeat False)
    named y = case mNode y of { MLocal _ -> True; MAccess {} -> True; _ -> False }


-- | the sub-expressions of an expression replaced, each with what is around it
descendOwners :: Monad f => Owners -> (Around -> MExpr -> f MExpr) -> Around -> MExpr -> f MExpr
descendOwners ow go ar e =
  case mNode e of
    MCall h args ->
      do  h' <- go (usedNext (Set.unions (map uses args)) ar) h
          args' <- turn (borrows h (length args)) (uses h) args
          return e { mNode = MCall h' args' }
    MRecord fs -> do { xs <- turn [] Set.empty (map snd fs); return e { mNode = MRecord (zip (map fst fs) xs) } }
    MTuple xs -> do { xs' <- turn [] Set.empty xs; return e { mNode = MTuple xs' } }
    MList xs -> do { xs' <- turn [] Set.empty xs; return e { mNode = MList xs' } }
    MLetVal v x b ->
      do  x' <- go (usedNext (uses b) ar) x
          let holder = case mNode x of { MGlobal c | Set.member c (owValues ow) -> Looks Nothing; _ -> Counted }
          b' <- go (holding [(v, holder)]) b
          return e { mNode = MLetVal v x' b' }
    MSeq x y -> do { x' <- go (usedNext (uses y) ar) x; y' <- go ar y; return e { mNode = MSeq x' y' } }
    MIf bs final ->
      do  let chain [] = return []
              chain ((c, b) : rest) =
                do  let later = Set.unions (uses b : uses final : [ Set.union (uses c2) (uses b2) | (c2, b2) <- rest ])
                    c' <- go (usedNext later ar) c
                    b' <- go ar b
                    ((c', b') :) <$> chain rest
          bs' <- chain bs
          final' <- go ar final
          return e { mNode = MIf bs' final' }
    MCase sc bs ->
      do  sc' <- go (usedNext (Set.unions (map (uses . snd) bs)) ar) sc
          let root = case mNode sc of { MLocal v -> Just v; _ -> Nothing }
              branch (p, b) = (,) p <$> go (holding [ (v, Looks root) | (v, _) <- patBinders p ]) b
          bs' <- mapM branch bs
          return e { mNode = MCase sc' bs' }
    MSpec v fcs bs token b -> do { b' <- go (holding [ (w, Counted) | (w, _, _) <- bs ]) b; return e { mNode = MSpec v fcs bs token b' } }
    MUnpack v c bs b -> do { b' <- go (holding [ (w, Counted) | (w, _, _) <- bs ]) b; return e { mNode = MUnpack v c bs b' } }
    node -> do { node' <- descendRc (go ar) node; return e { mNode = node' } }
  where
    uses = namesUsed ow
    turn = inTurn ow go ar
    holding vs = ar { arHolders = Map.union (Map.fromList vs) (arHolders ar) }
    borrows h count =
      case mNode h of
        MKernel name key -> maybe [] (map (/= 'o')) (kernelSig name key)
        MGlobal c | Just d <- Map.lookup c (owFunctions ow), count == length (mdParams d) -> map (== Borrowed) (paramOwns d)
        _ -> []
