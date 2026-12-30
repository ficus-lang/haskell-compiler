{-# OPTIONS_GHC -Wall #-}
{-# LANGUAGE PatternGuards #-}
module Firmiana.Mono.Spec.Keys
  ( requestRoot
  , requestRootKey
  , ordered
  , requestClone
  , keyForM
  , param
  , keyFor
  )
  where


-- Firmiana.Mono.Spec: clone keys and clone requests.


import Control.Monad (forM, when)
import Control.Monad.State.Strict (gets, modify')
import qualified Data.Graph as Graph
import qualified Data.Map.Strict as Map
import qualified Data.Sequence as Seq
import qualified Data.Set as Set
import qualified AST.Canonical as Can
import qualified AST.Prim.Name as N
import qualified AST.Prim.TypeName as T
import Firmiana.Mono.Class
import Firmiana.Mono.Erase (peelPattern)
import Firmiana.Mono.RowShape (rowParams)
import Firmiana.Mono.Ir
import Firmiana.Mono.Kernel
import qualified Firmiana.Mono.Marks as Marks
import qualified Firmiana.Mono.Once as Once
import qualified Reporting.Annotation as A
import Type.Dump (canonVars, kindList, moduleChars)
import Type.Readout

import Firmiana.Mono.Spec.Base (typeSizeUpTo, typeSizeLimit, growthMessage, CKey(..), Src(..), S(..), SM, SEnv(..), report, freshId)
import qualified Firmiana.Mono.Spec.ElmOrder as ElmOrder
import Firmiana.Mono.Spec.Growth (limitMessage, keySize, Verdict(..), admit)
import Firmiana.Mono.Spec.Types (patClass, classOfT, rowFieldsT, rowTypesT, classOfM, boxed, mtypeOf, appClassOf)



requestRoot :: String -> SM CloneId
requestRoot mainId =
  do  tops <- gets sTops
      case Map.lookup mainId tops of
        Nothing -> freshId
        Just src -> requestClone (CKey mainId Nothing (Key [])) src


-- | DOM-a: the root with a key (a static view's free `msg`)
requestRootKey :: String -> Key -> SM CloneId
requestRootKey mainId key =
  do  tops <- gets sTops
      case Map.lookup mainId tops of
        Nothing -> freshId
        Just src -> requestClone (CKey mainId Nothing key) src


-- | dependencies first: the clones in the order a depth first walk from the root finishes them. A cycle of clones (top level values
-- through a lambda: the `lazy` of parser combinators; only a cycle of two or more values matters) is the exception (FIX2): its members come out together, after everything the
-- cycle depends on, and inside the cycle in the order of the references that run when a value is initialised. A reference to a
-- lifted function (a lambda or local function) that is not called at that place, only made into a closure, runs later, as in Elm's
-- JS output (`cyclic$x()`), so it is not a dependency; a reference from the body of the lifted function is one when it is called.
ordered :: Map.Map CloneId MDef -> [CloneId] -> CloneId -> [MDef]
ordered done extra root =
  -- (A3b) the member clones of the structural helpers (`extra`) are roots too, visited before main (main stays last)
  Once.silenceTops logs (reverse (snd (foldl visit (Set.empty, []) (extra ++ [root]))))
  where
    logs = Once.loggers done
    -- (ONCE-1) Elm's order of the references, where it can be seen
    inOrder = case ElmOrder.elmRefs logs done root of { Just refs -> \c _ -> refs c; Nothing -> \_ d -> maybe [] exprRefs (mdBody d) }
    refsOf c = maybe [] (maybe [] exprRefs . mdBody) (Map.lookup c done)
    strongOf c = maybe [] (maybe [] (eagerRefs done) . mdBody) (Map.lookup c done)
    reachable = Set.toList (go Set.empty (extra ++ [root]))
      where go seen [] = seen
            go seen (c : cs) | Set.member c seen = go seen cs
                             | otherwise = go (Set.insert c seen) (refsOf c ++ cs)
    cycles = Map.fromList [ (c, ms) | Graph.CyclicSCC ms <- Graph.stronglyConnComp [ (c, c, refsOf c) | c <- reachable ]
                                    , length [ () | m <- ms, Just d <- [Map.lookup m done], mdKind d == Value ] > 1, c <- ms ]
    visit (seen, acc) c
      | Set.member c seen = (seen, acc)
      | otherwise =
          case (Map.lookup c cycles, Map.lookup c done) of
            (Just ms, _) ->
              let seen0 = foldr Set.insert seen ms
                  members = c : filter (/= c) ms
                  (seen', acc') = foldl visit (seen0, acc) (concatMap refsOf members)
                  inits = initOrder (Set.fromList ms) members
              in (seen', reverse [ d | m <- inits, Just d <- [Map.lookup m done] ] ++ acc')
            (Nothing, Nothing) -> (Set.insert c seen, acc)
            (Nothing, Just d) ->
              let (seen', acc') = foldl visit (Set.insert c seen, acc) (inOrder c d)
              in (seen', d : acc')
    -- the members of a cycle, each after the members it needs when it is initialised (depth first over the eager references;
    -- a cycle of those is a bug that Elm's compiler reports earlier: the order is then as the walk finds it)
    initOrder inside members = reverse (snd (foldl step (Set.empty, []) members))
      where
        step (seen, acc) m
          | Set.member m seen = (seen, acc)
          | otherwise = let (seen', acc') = foldl step (Set.insert m seen, acc) [ r | r <- strongOf m, Set.member r inside ] in (seen', m : acc')


-- | the references that are evaluated or called where they stand: not a function (lifted or top level) that is only made into a
-- closure (a bare `MGlobal` of a function, not the function of a call)
eagerRefs :: Map.Map CloneId MDef -> MExpr -> [CloneId]
eagerRefs done e =
  case mNode e of
    MGlobal c -> [ c | not (closureOnly c) ]
    MCall f args -> (case mNode f of { MGlobal c -> [c]; _ -> eagerRefs done f }) ++ concatMap (eagerRefs done) args
    _ -> concatMap (eagerRefs done) (children e)
  where
    -- COMPAT-fix1: a top level function that is not called here is only made into a closure too (`D.andThen tagDispatch`): its
    -- body runs later, so the values it reads are no dependency (before, `nestedDecoder = treeDecoder` read by `tagDispatch` was
    -- initialised before `treeDecoder`, a NULL)
    closureOnly c = maybe False (\d -> mdLifted d /= Nothing || mdKind d == Function) (Map.lookup c done)


requestClone :: CKey -> Src -> SM CloneId
requestClone ck@(CKey did owner key) src =
  do  known <- gets (Map.lookup ck . sClones)
      -- DESTRUCT-poly: an instance of a name that a let pattern binds is bound by the let's `case` (Spec.Expr specDestructPoly); where that is
      -- not in reach (something specialized after the let is done) it is a clone like any other
      let CloneId ownerK = maybe (CloneId (-1)) id owner
      bound <- gets (Set.member (did, ownerK) . sNames)
      case known of
        Just c ->
          do  noteKey bound c key
              held <- gets (Set.member c . sHeld)
              if held && not bound
                then modify' (\s -> s { sHeld = Set.delete c (sHeld s), sQueue = sQueue s Seq.|> (c, ck, src) })
                else return ()
              return c
        Nothing ->
          do  cid <- freshId
              noteKey bound cid key
              modify' (\s -> s { sClones = Map.insert ck cid (sClones s) })
              let Key parts = key
              growth <- gets sGrowth
              let (verdict, growth') = admit cid did (keySize (Map.elems (srcOuter src) ++ parts)) growth
              modify' (\s -> s { sGrowth = growth' })
              case verdict of
                Admitted | bound -> modify' (\s -> s { sHeld = Set.insert cid (sHeld s) })
                Admitted -> modify' (\s -> s { sQueue = sQueue s Seq.|> (cid, ck, src) })
                Refused -> report (limitMessage did key)
                Dropped -> return ()
              return cid


-- (INTEG-14) an instance of a name that a let pattern binds: Spec.Expr specDestructPoly asks for its key
noteKey :: Bool -> CloneId -> Key -> SM ()
noteKey bound (CloneId k) key =
  when bound $ modify' (\s -> s { sHeldKeys = Map.insert k key (sHeldKeys s) })


-- the key of a definition for the exact types of its variables (`keyFor` for types without variables)
keyForM :: String -> TType -> Map.Map String MType -> SM Key
keyForM cid scheme subst =
  do  marks <- gets sMarks
      enums <- gets sEnums
      let kinds = kindList scheme
      parts <- forM (canonVars scheme) $ \(n, i) ->
        do  let kind = if i < length kinds then kinds !! i else "any"
            let marked = not (Set.null (Marks.marksOf marks cid i)) || forcedExact cid i
            let exact = kind `elem` ["number", "comparable", "compappend"] || marked
            case Map.lookup n subst of
              Nothing
                | exact -> return (ByType (TyCon "ref" []))
                | kind == "appendable" -> return (ByApp AStr)
                | otherwise -> return (ByClass CRef)
              Just m
                | kind == "row" -> report ("cannot key the row variable v" ++ show i ++ " of the member " ++ cid) >> return (ByLayout [])
                | exact -> return (ByType m)
                | kind == "appendable" ->
                    do  tops <- gets sTops
                        return $ case m of
                          TyCon tid _ | Map.member (tid ++ "$$append") tops -> ByType m
                          TyCon "elm/core:List.List" [e] -> ByApp (AList (boxed (classOfM enums e)))
                          _ -> ByApp AStr
                | otherwise -> return (ByClass (boxed (classOfM enums m)))
      return (Key parts)


param :: SEnv -> (Int, Can.Pattern) -> SM (String, Class)
param se (i, pat0) =
  do  unions <- gets sUnions
      let pat@(A.At region p) = peelPattern unions pat0          -- ERASE-1: `(C x)` of an erased type is the parameter `x`
      cls <- patClass se pat
      let _ = region
      case p of
        Can.PVar n -> return (N.toChars n, cls)
        Can.PAnything -> return ("_a" ++ show i, cls)
        _ -> return ("_p" ++ show i, cls)          -- a pattern: matched in the body (wrapParams)



-- KEYS


keyFor :: SEnv -> String -> TType -> Subst -> (String -> Bool) -> SM Key
keyFor se cid scheme subst isOuter =
  do  marks <- gets sMarks
      enums <- gets sEnums
      unions <- gets sUnions
      let kinds = kindList scheme
      let env = seEnv se
      let dead n = not (Map.member n env)
      let viaUnion = unionRowVars unions scheme
      parts <- forM [ (n, i) | (n, i) <- canonVars scheme, not (isOuter n) ] $ \(n, i) ->
        do  let kind = if i < length kinds then kinds !! i else "any"
            let t = maybe (defaultKind KAny) (applyDefault dead) (Map.lookup n subst)
            let marked = not (Set.null (Marks.marksOf marks cid i)) || forcedExact cid i
            case () of
              -- (RP5) a row that is a parameter of a custom type (`getX : T r -> Int`, `type T r = T { r | x : Int }`) is keyed by
              -- its layout when the use gives one, so that `r.x`, `{ r | x = .. }` and `{ x }` in the body find their slots
              _ | kind == "any", Set.member n viaUnion, not marked, Just fl <- rowFieldsT enums env t -> return (ByLayout fl)
                -- COMPAT-FIX2, case 4: a marked row is keyed by the exact types of its fields
                | kind == "row", marked, Right ms <- rowTypesT env t ->
                    let m = TyRecord ms
                    in if typeSizeUpTo typeSizeLimit m >= typeSizeLimit then report (growthMessage cid) >> return (ByType (TyRecord [])) else return (ByType m)
                | kind == "row" ->
                    case rowFieldsT enums env t of
                      Just fl -> return (ByLayout fl)
                      -- (RP6) a row that nothing at this use fixes (`use w`: it was defaulted): no value of it reaches this
                      -- clone, so the empty row is a valid instance
                      Nothing | TRef _ <- t -> return (ByLayout [])
                      Nothing -> report ("cannot key the row variable v" ++ show i ++ " of " ++ cid) >> return (ByLayout [])
                | kind `elem` ["number", "comparable", "compappend"] || marked ->
                    case mtypeOf env t of
                      Right m | typeSizeUpTo typeSizeLimit m >= typeSizeLimit -> report (growthMessage cid) >> return (ByType (TyCon "ref" []))
                      Right m -> return (ByType m)
                      Left why -> report ("cannot key " ++ cid ++ " v" ++ show i ++ ": " ++ why) >> return (ByClass CRef)
                | kind == "appendable" ->
                    do  tops <- gets sTops
                        -- (ATTACH A3) a custom type with an `append` member is keyed by its exact type
                        case mtypeOf env t of
                          Right m@(TyCon tid _) | Map.member (tid ++ "$$append") tops -> return (ByType m)
                          _ -> return (ByApp (appClassOf enums env t))
                | otherwise -> return (ByClass (boxed (classOfT enums env t)))
      return (Key parts)


-- (RP5) the variables of a scheme that stand at a row parameter of a custom type (RowShape.rowParams)
unionRowVars :: Map.Map String UnionShape -> TType -> Set.Set String
unionRowVars unions t =
  case t of
    TCon h n args ->
      let tid = moduleChars h ++ "." ++ N.toChars (T.nameToName n)
          rows = rowParams unions tid
          here = Set.fromList [ v | (j, a) <- zip [0 ..] args, Set.member j rows, TVar v _ _ <- [strip a] ]
      in Set.unions (here : map go args)
    TFun a b -> Set.union (go a) (go b)
    TPair a b -> Set.union (go a) (go b)
    TTriple a b c -> Set.unions [go a, go b, go c]
    TRecord fields ext -> Set.unions (maybe Set.empty go ext : map go (Map.elems fields))
    TAlias _ _ _ real -> go real
    _ -> Set.empty
  where
    go = unionRowVars unions
