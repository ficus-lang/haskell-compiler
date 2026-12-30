{-# OPTIONS_GHC -Wall #-}
{-# LANGUAGE PatternGuards #-}
-- | COMPAT-FIX2, case 2: the initialiser of a top level value is one C function, and all of them are inlined into `fmn_init`. The
-- initialiser of a literal with thousands of entries is so large that gcc -O2 does not finish and that V8 refuses the page (a function has
-- at most 7654321 bytes). Here the body of a value above `ownerLimit` is divided; every smaller body, and so its C text, stays as it is.
--
--   * A constant list (literals, constructors, records, functions as values, earlier values) becomes values of its own, each a part of the
--     list that ends in the next part: `x1 :: x2 :: rest`. So each is static data when its parts are (CGen.StaticData), at any length.
--   * Any other list becomes calls of functions, one for each part, in the order of the elements, whose results are appended.
--   * Any other large expression becomes a call of a function.
--
-- The free variables of a part are the parameters of its function (one unit parameter if there are none), so the order of evaluation is
-- that of the program. An expression that refers to a lifted function with captured variables stays where it is.
module Firmiana.Mono.InitSplit
  ( splitInits
  , apart
  , isPart
  )
  where


import Control.Monad.State.Strict (State, get, put, runState)
import qualified Data.List as List
import qualified Data.Map.Strict as Map
import qualified Data.Set as Set

import Firmiana.DevBuild (production)
import Firmiana.Mono.Class
import Firmiana.Mono.Free (captures, freeVars)
import Firmiana.Mono.Ir
import Firmiana.Mono.Layout (nptrOf)
import Firmiana.Mono.LiftConst (mapChildren)


-- | the cost of an expression is about 1/70 of the bytes of its C text: a value of about 280 KB is divided into parts of about 100 KB;
-- above about 1 MB in all, no initialiser is inlined into `fmn_init`
ownerLimit, partLimit, togetherLimit :: Int
ownerLimit = 4000
partLimit = 1500
togetherLimit = 16000


nodeCost :: MExpr -> Int
nodeCost e = 1 + nptrOf [mRep e]


cost :: MExpr -> Int
cost e = List.foldl' (\n k -> n + cost k) (nodeCost e) (children e)


-- | are these initialisers so large together that the C compiler must not inline them into `fmn_init`?
apart :: [MDef] -> Bool
apart values = sum [ cost b | d <- values, Just b <- [mdBody d] ] > togetherLimit


partSuffix :: String
partSuffix = "$init"


-- | a function made here; the C compiler must not inline it either
isPart :: MDef -> Bool
isPart d = mdKind d == Function && partSuffix `List.isSuffixOf` mdName d


splitInits :: MProgram -> MProgram
splitInits prog
  | all (not . large) clones = prog
  | otherwise = prog { mpClones = concat (snd (List.mapAccumL visit (next0, Set.empty) clones)) }
  where
    clones = mpClones prog
    caps = captures clones
    capturing = Map.keysSet (Map.filter (not . null) caps)
    next0 = 1 + maximum (0 : [ n | d <- clones, let CloneId n = mdClone d ])
    values = Set.fromList [ mdClone d | d <- clones, mdKind d == Value ]
    large d = case mdBody d of { Just b | mdKind d == Value -> cost b > ownerLimit; _ -> False }

    -- `static`: the values that are static data as they are
    visit (next, static) d =
      case mdBody d of
        Just b
          | mdKind d == Value, production (), cost b <= staticLimit, constant b, all (`Set.member` static) (valuesOf b) ->
              ((next, Set.insert (mdClone d) static), [d])
          | large d ->
              let (b', st) = runState (whole b) (St next [])
              in ((stNext st, static), reverse (stNew st) ++ [d { mdBody = Just b' }])
        _ -> ((next, static), [d])
      where
        -- the body itself: only its parts are taken out, unless it is a list
        whole b = case mNode b of { MList _ -> fst <$> divide b; _ -> fst <$> below b }

        -- the expression with its large parts taken out, and what it costs now
        divide :: MExpr -> State St (MExpr, Int)
        divide e
          | MList xs <- mNode e, constant e, cost e > partLimit, c : _ <- map (elemClass . mRep) xs =
              do  e' <- constantList c e xs
                  return (e', nodeCost e')
          | otherwise =
              do  (e', n) <- below e
                  case mNode e' of
                    MList xs | n > partLimit, not (captured e'), c : _ <- map (elemClass . mRep) xs ->
                      do  calls <- mapM (\ys -> outline e' { mNode = MList ys }) (groups xs)
                          return (List.foldr1 (append c e') calls, 4 * length calls)
                    _ | n > partLimit, not (captured e'), worth e' ->
                          do  e'' <- outline e'
                              return (e'', cost e'')
                      | otherwise -> return (e', n)

        below e =
          do  e' <- mapChildren (fmap fst . divide) e
              return (e', cost e')

        constantList c e xs =
          do  let parts = reverse (groups xs)
              List.foldl' (\rest ys -> do { t <- rest; constantPart c e ys t }) (return e { mNode = MList [] }) parts

        constantPart c e ys rest =
          do  let cons x t = e { mNode = MCall (MExpr CRef (MKernel "elm/core:List.cons" (Key [ByClass c]))) [x, t] }
              name <- add Value [] (case mNode rest of { MList [] -> e { mNode = MList ys }; _ -> foldr cons rest ys })
              return e { mNode = MGlobal name }

        append c e a b = e { mNode = MCall (MExpr CRef (MKernel "elm/core:Basics.append" (Key [ByApp (AList c)]))) [a, b] }

        outline e =
          do  let free = Map.toList (freeVars caps e)
                  (ps, as) = if null free then ([("_u", CUnit)], [MExpr CUnit (MLit LUnit)]) else (free, [ MExpr c (MLocal n) | (n, c) <- free ])
              name <- add Function ps e
              return e { mNode = MCall (MExpr CRef (MGlobal name)) as }

        add :: DefKind -> [(String, Class)] -> MExpr -> State St CloneId
        add kind ps e =
          do  st <- get
              let c = CloneId (stNext st)
                  new = MDef { mdClone = c, mdName = mdName d ++ partSuffix, mdKey = Key [], mdKind = kind, mdParams = ps
                             , mdResult = mRep e, mdBody = Just e, mdInit = Nothing, mdNeeds = [], mdLifted = Nothing
                             , mdVars = [], mdOwn = [], mdTwin = Nothing, mdCapsOwned = False, mdToken = Nothing, mdResType = Nothing }
              put (St (stNext st + 1) (new : stNew st))
              return c

    captured e =
      case mNode e of
        MGlobal c -> Set.member c capturing
        _ -> any captured (children e)

    -- not a function value or the parts of a call: `h` in `h x` is no value to return
    -- nor a struct when the program has functions that give the slots of a cell: their result is matched at once (UnboxClosureCheck)
    worth e = plain (mRep e) && case mNode e of { MGlobal _ -> False; MKernel _ _ -> False; MCtor _ _ _ -> False; MLam _ _ -> False; _ -> True }

    plain c = case c of { CStruct _ -> Map.null (scUnflat (mpSlots prog)); _ -> True }

    constant e =
      case mNode e of
        MLit _ -> True
        MGlobal c -> not (Set.member c capturing)
        MCtor _ _ _ -> True
        MCall (MExpr _ (MCtor _ _ (Key ps))) as -> length ps == length as && all constant as
        MCall (MExpr _ (MKernel "elm/core:List.cons" _)) as -> all constant as
        MRecord _ -> all constant (children e)
        MTuple _ -> all constant (children e)
        MList _ -> all constant (children e)
        _ -> False

    valuesOf e =
      case mNode e of
        MGlobal c -> [ c | Set.member c values ]
        _ -> concatMap valuesOf (children e)


-- | above this a constant value may be too large for one static value (StaticData.cellCap)
staticLimit :: Int
staticLimit = 200000


data St = St { stNext :: Int, stNew :: [MDef] }     -- the new clones, newest first


-- | the class of a list cell's element: a struct is boxed
elemClass :: Class -> Class
elemClass c = case c of { CStruct _ -> CRef; _ -> c }


-- | the elements in parts of about `partLimit`, never empty
groups :: [MExpr] -> [[MExpr]]
groups = go [] 0
  where
    go acc _ [] = [ reverse acc | not (null acc) ]
    go acc n (x : xs)
      | not (null acc) && n + k > partLimit = reverse acc : go [x] k xs
      | otherwise = go (x : acc) (n + k) xs
      where k = cost x
