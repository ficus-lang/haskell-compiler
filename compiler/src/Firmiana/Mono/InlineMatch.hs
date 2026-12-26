{-# OPTIONS_GHC -Wall #-}
{-# LANGUAGE PatternGuards #-}
module Firmiana.Mono.InlineMatch
  ( inlineMatchOn
  , inlineMatches
  )
  where


-- CLO-RET slice 4 (docs/notes/CLO-RET.md): a small function that takes one of its parameters apart is inlined where that argument is a call.
--
-- `Maybe.andThen (\( j, x ) -> ..) (parse i s)` needs the cell of what `parse` returns: rule 2 (Firmiana.Mono.Unbox) gives slots only to a
-- `case` on the call. Firmiana.Mono.Inline puts `Maybe.andThen` in place only when it knows the constructor. This pass does so when the
-- argument is a call whose result can come as slots:
--
--   f a0 .. (g ..) .. an     where  f p0 .. pk .. pn = case pk of branches
--
-- becomes `case g .. of branches`. No name is known here; the conditions are:
--
--   * `f` does not call itself, its body is the `case`, and `pk` is used nowhere else in it;
--   * `g ..` is a call of a known function whose result type has a layout (Firmiana.Mono.UnboxClosure.canonOf), or of a function value,
--     where the patterns tell the layout;
--   * that type is not a recipe (Firmiana.Mono.Recipe: one constructor, with a function in it): Known needs the call of `f` to put the
--     maker's function into it (Iter fusion);
--   * the arguments after `pk` need no evaluation (a variable, a literal, a function, a constructor without arguments). Those before it are
--     bound by `let` in their order. So every argument is evaluated once and in the order of the call;
--   * the body has at most `matchLimit` nodes, or this is the only reference to `f` and it has at most `onceLimit`.
--
-- A function that a branch calls by name, where it uses variables of `f` (Known's copies: `andThen` with its function put in) or came as an
-- argument (a lambda), is put in place too, with the same limits (`lambdaLimit`): no closure is built. A lifted function finds its owner's
-- variables by name, so when one that stays needs a variable that gets a new name here, `f` is not inlined.
--
-- A type variable's value that is a struct is a reference (its box) in `f`; where the branch tells the struct, the pattern gets it
-- (`retype`), so that the layout is that of the call.
--
-- It runs before Firmiana.Mono.Known, which then specialises the branches as if the `case` stood in the source; after Inline it would find
-- the same calls, but Known would have copied `f` for them and seen less of the function in the branch (calc: 11.2 against 6.5 G cycles).
--
-- Clones without a reference left are dropped. The result is an ordinary Mono program. FIRMIANA_NO_INLINEMATCH=1 turns the pass off.


import Control.Monad (forM)
import Control.Monad.State.Strict (State, evalState, gets, modify', runState, state)
import qualified Data.Map.Strict as Map
import Data.Maybe (isJust)
import qualified Data.Set as Set

import Firmiana.Mono.Class
import Firmiana.Mono.Free (captures, patVars)
import Firmiana.Mono.Inline (atom, binders, descend, fresh, freshPat, freshen, hasLam, isStruct, sizeAtMost, uses)
import qualified Firmiana.Mono.Inline as Inline
import Firmiana.Mono.Ir
import Firmiana.Mono.Recipe (recipeTypes)
import Firmiana.Mono.UnboxBoxedField (matchSwitch)
import Firmiana.Mono.UnboxClosure
import Firmiana.Mono.UnboxVersionC (versionCOn)


-- FIRMIANA_NO_INLINEMATCH, and on only with version C, which takes the slots
inlineMatchOn :: Bool
inlineMatchOn = versionCOn && matchSwitch


-- the largest function (nodes) that is copied to its calls, the largest function of a branch that is, and the largest one that is moved to
-- the only place that names it
matchLimit, lambdaLimit, onceLimit :: Int
matchLimit = 24
lambdaLimit = 24
onceLimit = 200


data Cx =
  Cx
    { cxDefs :: Map.Map CloneId MDef
    , cxTypes :: Types
    , cxRecipes :: Set.Set String                -- the types whose values are recipes
    , cxCaps :: Map.Map CloneId [(String, Class)]
    , cxRefs :: Map.Map CloneId Int              -- the references to a clone in the program
    , cxMatch :: Map.Map CloneId Int             -- the functions of the rule: the position of the parameter they take apart
    }


data St =
  St
    { stNext :: !Int
    , stDone :: Map.Map CloneId MExpr
    , stTaken :: Set.Set CloneId                 -- the clones that were put in place somewhere
    , stStats :: Map.Map String Int
    }


type W = State St


bump :: String -> W ()
bump key = modify' (\s -> s { stStats = Map.insertWith (+) key 1 (stStats s) })


-- the names come from Inline's supply, above any number that it reaches itself later
names :: Inline.M a -> W a
names m = state (\s -> let (x, (k, _, _)) = runState m (stNext s, 0, 0) in (x, s { stNext = k }))


firstName :: Int
firstName = 100000000


-- | the program with the rule applied in every body, and what was done
inlineMatches :: MProgram -> (MProgram, [(String, Int)])
inlineMatches prog
  | not inlineMatchOn = (prog, [])
  | otherwise = evalState run (St firstName Map.empty Set.empty Map.empty)
  where
    clones = mpClones prog
    caps = captures clones
    fixed = maybe [] pure (mpMain prog) ++ Map.elems (mpMembers prog)
    cx = Cx
      { cxDefs = Map.fromList [ (mdClone d, d) | d <- clones ]
      , cxTypes = typesOf prog
      , cxRecipes = recipeTypes (mpUnions prog)
      , cxCaps = caps
      , cxRefs = Map.fromListWith (+) [ (c, 1) | c <- fixed ++ concat [ maybe [] exprRefs (mdBody d) ++ mdNeeds d | d <- clones ] ]
      , cxMatch = Map.fromList [ (mdClone d, k) | d <- clones, mdKind d == Function, Just (mdClone d) /= mpMain prog, Just b <- [mdBody d]
                                                , mdClone d `notElem` exprRefs b, not (hasLam b), Just (k, _) <- [matchOf caps d b] ]
      }
    run =
      do  bodies <- mapM one clones
          taken <- gets stTaken
          stats <- gets stStats
          let clones' = [ d { mdBody = b } | (d, b) <- zip clones bodies ]
          return (prog { mpClones = sweep fixed taken clones' }, Map.toList stats)
    one d | Just (mdClone d) == mpMain prog = return (mdBody d)
          | otherwise = bodyOf cx [] (mdClone d)


-- the clones that were put in place and that nothing names any more go
sweep :: [CloneId] -> Set.Set CloneId -> [MDef] -> [MDef]
sweep fixed taken clones
  | length left == length clones = clones
  | otherwise = sweep fixed taken left
  where
    left = [ d | d <- clones, not (Set.member (mdClone d) taken) || Set.member (mdClone d) held ]
    held = Set.fromList (fixed ++ concat [ filter (/= mdClone d) (maybe [] exprRefs (mdBody d)) ++ mdNeeds d ++ maybe [] pure (mdLifted d) | d <- clones ])


-- | the parameter that the body takes apart, and the alternatives
matchOf :: Map.Map CloneId [(String, Class)] -> MDef -> MExpr -> Maybe (Int, [(MPat, MExpr)])
matchOf caps d body =
  case mNode body of
    MCase s bs
      | MLocal p <- mNode s, mRep s == CRef, opens bs, [k] <- [ i | (i, (n, _)) <- zip [0 .. length (mdParams d) - 1] (mdParams d), n == p ]
      , all ((== 0) . uses p . snd) bs, p `notElem` concatMap (named caps . snd) bs -> Just (k, bs)
    _ -> Nothing


-- | the variables that the lifted functions in an expression use by name
named :: Map.Map CloneId [(String, Class)] -> MExpr -> [String]
named caps e = [ n | c <- exprRefs e, (n, _) <- Map.findWithDefault [] c caps ]


-- | the body of a clone with the rule applied. `stack`: the clones whose bodies are being done; one of them is taken as it was
bodyOf :: Cx -> [CloneId] -> CloneId -> W (Maybe MExpr)
bodyOf cx stack c =
  do  done <- gets (Map.lookup c . stDone)
      case (done, Map.lookup c (cxDefs cx) >>= mdBody) of
        (Just b, _) -> return (Just b)
        (_, Just b)
          | c `elem` stack -> return (Just b)
          | otherwise ->
              do  b' <- walk cx (c : stack) b
                  modify' (\s -> s { stDone = Map.insert c b' (stDone s) })
                  return (Just b')
        _ -> return Nothing


walk :: Cx -> [CloneId] -> MExpr -> W MExpr
walk cx stack (MExpr cls node) =
  do  node' <- descend (walk cx stack) node
      let e = MExpr cls node'
      case node' of
        MCall h args
          | MGlobal f <- mNode h, Just k <- Map.lookup f (cxMatch cx), f `notElem` stack, Just d <- Map.lookup f (cxDefs cx)
          , length args == length (mdParams d), slotsCall cx d k (args !! k) ->
              do  bump "match-sites"
                  r <- inlineAt cx stack cls d k args
                  case r of
                    Left why -> bump ("match-refused-" ++ why) >> return e
                    Right e' -> bump "match-inlined" >> modify' (\s -> s { stTaken = Set.insert f (stTaken s) }) >> return e'
        _ -> return e


-- | a call whose result can come as slots
slotsCall :: Cx -> MDef -> Int -> MExpr -> Bool
slotsCall cx d k e =
  case mNode e of
    MCall h as
      | mRep e /= CRef -> False
      | MGlobal g <- mNode h, Just gd <- Map.lookup g (cxDefs cx), mdKind gd == Function ->
          length as == length (mdParams gd) && isJust (mdBody gd) && slotted (mdResType gd >>= canonOf (cxTypes cx))
      | isJust (unknownArgs (cxDefs cx) e) -> slotted (mdBody d >>= matchOf (cxCaps cx) d >>= \(k', bs) -> if k' == k then siteCanon (cxTypes cx) bs else Nothing)
    _ -> False
  where slotted = maybe False (\cn -> not (Set.member (fst (cnKey cn)) (cxRecipes cx)))


-- | an argument that needs no evaluation
ready :: MExpr -> Bool
ready e = atom e || case mNode e of { MGlobal _ -> True; MKernel _ _ -> True; MCtor _ _ _ -> True; _ -> False }


small :: Cx -> Int -> CloneId -> MExpr -> Bool
small cx limit c b = sizeAtMost (if Map.lookup c (cxRefs cx) == Just 1 then onceLimit else limit) b


-- THE RULE


inlineAt :: Cx -> [CloneId] -> Class -> MDef -> Int -> [MExpr] -> W (Either String MExpr)
inlineAt cx stack cls d k args
  | not (all ready (drop (k + 1) args)) = return (Left "order")
  | not (and [ mRep a == c || (c == CRef && isStruct (mRep a)) | (a, (_, c)) <- zip args (mdParams d) ]) = return (Left "class")
  | not (mdResult d == cls || (mdResult d == CRef && isStruct cls)) = return (Left "class")
  | otherwise =
      do  body <- bodyOf cx stack (mdClone d)
          case body >>= \b -> (,) b <$> matchOf (cxCaps cx) d b of
            Just (b, (k', bs)) | k' == k, small cx matchLimit (mdClone d) b -> go bs
                               | otherwise -> return (Left "size")
            Nothing -> return (Left "shape")
  where
    go bs0 =
      do  -- the functions of the branches that use variables of `f`, in the names of `f`
          let own = Set.fromList (map fst (mdParams d) ++ concat [ patVars p ++ binders b | (p, b) <- bs0 ])
              usesOwn c = any (\(n, _) -> Set.member n own) (Map.findWithDefault [] c (cxCaps cx))
          bs1 <- forM bs0 (\(p, b) -> (,) p <$> beta cx (mdClone d : stack) usesOwn b)
          let kept = Set.fromList (map fst (mdParams d) ++ concat [ patVars p ++ binders b | (p, b) <- bs1 ])
          if any (`Set.member` kept) (concatMap (named (cxCaps cx) . snd) bs1) then return (Left "names") else
            do  let others = [ (p, c, a) | (i, ((p, c), a)) <- zip [0 .. length args - 1] (zip (mdParams d) args), i /= k ]
                    total p = sum (map (uses p . snd) bs1)
                    heads p = sum (map (called p . snd) bs1)
                    put (p, c, a) = mRep a == c && (atom a || case mNode a of
                                                                MGlobal l -> null (Map.findWithDefault [] l (cxCaps cx)) || heads p == total p
                                                                MKernel _ _ -> True
                                                                MCtor _ _ _ -> True
                                                                _ -> False)
                binds <- forM others (\x@(p, _, a) -> if put x then return (p, Left (mNode a)) else do { p' <- names (fresh p); return (p, Right (p', a)) })
                let env0 = Map.fromList [ (p, either id (MLocal . fst) b) | (p, b) <- binds ]
                    boxes = Map.fromList [ (p', mRep a) | ((_, c, _), (_, Right (p', a))) <- zip others binds, mRep a /= c ]
                    given = Set.fromList [ l | (_, Left (MGlobal l)) <- binds ]
                bs2 <- forM bs1 (\(p, b) -> names (do { (p', env) <- freshPat env0 p; b' <- freshen env b; return (p', b') }))
                bs3 <- forM bs2 (\(p, b) -> (,) p <$> beta cx (mdClone d : stack) (`Set.member` given) b)
                case mapM (branch boxes) bs3 of
                  Nothing -> return (Left "struct")
                  Just bs4 ->
                    return (Right (foldr (\(p, b) acc ->
                                            case b of
                                              Left _ -> acc
                                              Right (p', a) | total p > 0 -> MExpr cls (MLetVal p' a acc)
                                                            | atom a -> acc
                                                            | otherwise -> MExpr cls (MSeq a acc))
                                         (MExpr cls (MCase (args !! k) bs4)) binds))
    result = if mdResult d == cls then Nothing else Just cls
    fieldsOfCall = callFields cx (args !! k)
    -- the structs that the call or the branch tells for the variables of the pattern
    branch boxes (p, b) =
      let told = case mpNode p of
                   PCtor _ t ps -> Map.fromList [ (v, c) | (i, MPat CRef (PVar v)) <- zip [0 .. length ps - 1] ps, Just c <- [structOf cx result v b (fieldsOfCall t i)] ]
                   _ -> Map.empty
          try vs = (,) (retypePat vs p) <$> retype (Map.union vs boxes) result b
      in case try told of
           Just r -> Just r
           Nothing -> try Map.empty


-- | the class of a field of the result of a known function, by tag and position, as far as its type tells it
callFields :: Cx -> MExpr -> Int -> Int -> Maybe Class
callFields cx e t i =
  case mNode e of
    MCall h _ | MGlobal g <- mNode h, Just cn <- Map.lookup g (cxDefs cx) >>= mdResType >>= canonOf (cxTypes cx)
              , Just cs <- lookup t (snd (cnKey cn)), c : _ <- drop i cs -> Just c
    _ -> Nothing


-- how often a variable is the function of a call
called :: String -> MExpr -> Int
called v e = here + sum (map (called v) (children e))
  where here = case mNode e of { MCall h (_ : _) | MLocal n <- mNode h, n == v -> 1; _ -> 0 }


-- FUNCTIONS OF THE BRANCHES


-- | the calls of the functions that `wanted` names, with the function's body in place. A struct that such a function returns where a
-- reference is wanted (its box) may stand as the argument of a call, a constructor, a tuple, a record or a list: the generator boxes it there
beta :: Cx -> [CloneId] -> (CloneId -> Bool) -> MExpr -> W MExpr
beta cx stack wanted = go False
  where
    go boxed e =
      case mNode e of
        MCall h as
          | converting h ->
              do  as' <- mapM (go True) as
                  let e' = e { mNode = MCall h as' }
                  case mNode h of
                    MGlobal l | wanted l, l `notElem` stack, Just d <- Map.lookup l (cxDefs cx) ->
                      do  r <- betaAt cx stack boxed (mRep e) d as'
                          case r of
                            Just b -> bump "match-functions" >> modify' (\s -> s { stTaken = Set.insert l (stTaken s) }) >> return b
                            Nothing -> return e'
                    _ -> return e'
        MTuple xs -> (\xs' -> e { mNode = MTuple xs' }) <$> mapM (go True) xs
        MList xs -> (\xs' -> e { mNode = MList xs' }) <$> mapM (go True) xs
        MRecord fs -> (\fs' -> e { mNode = MRecord fs' }) <$> mapM (\(n, x) -> (,) n <$> go True x) fs
        n -> (\n' -> e { mNode = n' }) <$> descend (go False) n
    converting h = case mNode h of { MGlobal _ -> True; MCtor _ _ _ -> True; _ -> False }


betaAt :: Cx -> [CloneId] -> Bool -> Class -> MDef -> [MExpr] -> W (Maybe MExpr)
betaAt cx stack boxed cls d as
  | mdKind d /= Function || length as /= length (mdParams d) = return Nothing
  | not (sameResult || isStruct cls && mdResult d == CRef) = return Nothing
  | not (and [ mRep a == c || isStruct c && mRep a == CRef || c == CRef && isStruct (mRep a) | (a, (_, c)) <- zip as (mdParams d) ]) = return Nothing
  | otherwise =
      do  body <- bodyOf cx stack (mdClone d)
          case body of
            Just b | small cx lambdaLimit (mdClone d) b, not (hasLam b), mdClone d `notElem` exprRefs b
                   , not (any (`elem` (map fst (mdParams d) ++ binders b)) (named (cxCaps cx) b)) ->
              do  binds <- forM (zip (mdParams d) as) (\((p, c), a) -> if atom a && mRep a == c then return (p, c, Left (mNode a)) else do { p' <- names (fresh p); return (p, c, Right (p', a)) })
                  let env = Map.fromList [ (p, either id (MLocal . fst) x) | (p, _, x) <- binds ]
                      boxes = Map.fromList [ (p', mRep a) | (_, c, Right (p', a)) <- binds, c == CRef, isStruct (mRep a) ]
                  b' <- names (freshen env b)
                  return (fmap (\b2 -> foldr bind b2 binds) (retype boxes (if sameResult then Nothing else Just cls) b'))
            _ -> return Nothing
  where
    sameResult = mdResult d == cls || boxed && cls == CRef && isStruct (mdResult d)
    bind (_, c, x) acc =
      case x of
        Left _ -> acc
        Right (p', a) | mRep a == c || c == CRef -> MExpr (mRep acc) (MLetVal p' a acc)
                      | otherwise -> MExpr (mRep acc) (MCase a [(MPat c (PVar p'), acc)])        -- the box is opened


-- STRUCTS OF TYPE VARIABLES


-- | the struct that a reference variable holds the box of, when its uses tell it: an argument of a function that takes a struct, a `case`
-- that opens the box, the result where a struct is wanted (`res`); or `known`, from the type of the call
structOf :: Cx -> Maybe Class -> String -> MExpr -> Maybe Class -> Maybe Class
structOf cx res v e0 known =
  case Set.toList (Set.fromList (filter isStruct (maybe [] pure known ++ tl e0 []))) of
    [c] -> Just c
    _ -> Nothing
  where
    isV e = case mNode e of { MLocal n -> n == v; _ -> False }
    tl e acc =
      case mNode e of
        MLocal n | n == v -> maybe acc (: acc) res
        MLetVal _ x b -> nt x (tl b acc)
        MSeq a b -> nt a (tl b acc)
        MIf arms el -> foldr (\(c, b) -> nt c . tl b) (tl el acc) arms
        MCase s bs -> scrutinee s bs (foldr (tl . snd) acc bs)
        _ -> nt e acc
    nt e acc =
      case mNode e of
        MCase s bs -> scrutinee s bs (foldr (nt . snd) acc bs)
        MCall h as | MGlobal g <- mNode h, Just d <- Map.lookup g (cxDefs cx), length as == length (mdParams d) ->
          [ c | (a, (_, c)) <- zip as (mdParams d), isV a ] ++ foldr nt acc as
        _ -> foldr nt acc (children e)
    scrutinee s bs acc
      | isV s = [ mpRep p | (p, _) <- bs ] ++ acc
      | otherwise = nt s acc


retypePat :: Map.Map String Class -> MPat -> MPat
retypePat vs p =
  case mpNode p of
    PCtor n t ps -> p { mpNode = PCtor n t (map field ps) }
    _ -> p
  where field q = case mpNode q of { PVar v | Just c <- Map.lookup v vs -> q { mpRep = c }; _ -> q }


-- | an expression with these variables at their struct class, and its result at `res`. Such a variable may be the argument of a call or a
-- constructor, a part of a tuple, a record or a list (the generator boxes it where a reference is wanted), what a `case` opens, or the result
-- when that is of its class; Nothing when it is anywhere else
retype :: Map.Map String Class -> Maybe Class -> MExpr -> Maybe MExpr
retype vs0 res e0
  | Map.null vs0 && res == Nothing = Just e0
  | otherwise = tl vs0 e0
  where
    new c = maybe c id res
    tl vs e@(MExpr c n) =
      case n of
        MLocal v | Just vc <- Map.lookup v vs -> if res == Just vc then Just (MExpr vc n) else Nothing
        MLetVal x v b -> (\v' b' -> MExpr (new c) (MLetVal x v' b')) <$> nt vs v <*> tl vs b
        MSeq a b -> (\a' b' -> MExpr (new c) (MSeq a' b')) <$> nt vs a <*> tl vs b
        MIf arms el -> (\arms' el' -> MExpr (new c) (MIf arms' el')) <$> mapM (\(a, b) -> (,) <$> nt vs a <*> tl vs b) arms <*> tl vs el
        MCase s bs -> cases tl (new c) vs s bs
        MCall _ _ | Just r <- res, isCall n -> (\e' -> e' { mRep = r }) <$> nt vs e
        _ | res == Nothing -> nt vs e
          | otherwise -> Nothing
    -- a call of a function whose result is a reference gives the box, and at a struct class the struct in it
    isCall n = case n of { MCall h _ -> case mNode h of { MCtor _ _ _ -> False; MKernel _ _ -> False; _ -> True }; _ -> False }
    nt vs (MExpr c n) =
      case n of
        MLocal v | Map.member v vs -> Nothing
        MCall h as | plainHead h -> (\h' as' -> MExpr c (MCall h' as')) <$> nt vs h <*> mapM (arg vs) as
        MTuple xs -> MExpr c . MTuple <$> mapM (arg vs) xs
        MList xs -> MExpr c . MList <$> mapM (arg vs) xs
        MRecord fs -> MExpr c . MRecord <$> mapM (\(f, x) -> (,) f <$> arg vs x) fs
        MCase s bs -> cases nt c vs s bs
        _ -> MExpr c <$> descend (nt vs) n
    plainHead h = case mNode h of { MKernel _ _ -> False; _ -> True }
    arg vs e =
      case mNode e of
        MLocal v | Just vc <- Map.lookup v vs -> Just (MExpr vc (MLocal v))
        _ -> nt vs e
    cases go c vs s bs =
      case (mNode s, bs) of
        -- the box is opened: the variable is the struct now
        (MLocal v, [(MPat pc (PVar q), b)]) | Just vc <- Map.lookup v vs, pc == vc -> rename q v <$> go vs b
        (MLocal v, [(p, b)]) | Just vc <- Map.lookup v vs -> if mpRep p == vc then (\b' -> MExpr c (MCase (MExpr vc (MLocal v)) [(p, b')])) <$> go vs b else Nothing
        _ -> (\s' bs' -> MExpr c (MCase s' bs')) <$> nt vs s <*> mapM (\(p, b) -> (,) p <$> go vs b) bs
    rename q v e = case mNode e of { MLocal n | n == q -> e { mNode = MLocal v }; n -> e { mNode = runIdentityOf (descend (Just . rename q v) n) n } }
    runIdentityOf m n = maybe n id m
