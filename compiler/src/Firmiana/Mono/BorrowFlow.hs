{-# OPTIONS_GHC -Wall #-}
{-# LANGUAGE PatternGuards #-}
module Firmiana.Mono.BorrowFlow
  ( Flow
  , Found
  , flowOf
  , levels
  )
  where


-- CS-5 (docs/notes/CS-5.md): the body of a function as Firmiana.Mono.BorrowCalls reads it: where the values of its result and of the
-- arguments of its calls come from.
--
-- The levels (0 a view, 1 a new cell of views, 2 perhaps unique) go up while the borrow inference runs, but what is new, what is read
-- out of what, and whether a variable is used again after a place are properties of the body. `flowOf` finds them in one walk from the
-- last use back; `levels` then follows the values, with the levels as they are in that round.


import qualified Data.List as List
import qualified Data.Map.Strict as Map
import Data.Maybe (isJust)
import qualified Data.Set as Set

import Firmiana.Mono.Class
import Firmiana.Mono.Free
import Firmiana.Mono.Ir
import Firmiana.Mono.Kernel (kernelResultBorrowed, updateKernels)
import Firmiana.Mono.Reuse (appCell)


data Flow
  = Level Int                                    -- a level that is known
  | Var String                                   -- the last use of a variable
  | Bind String Flow Flow
  | After [Flow] Flow                            -- the first ones for the calls in them; the level is that of the last
  | Call CloneId [(Bool, Flow)]                  -- the arguments (is the class one with counts?); the level of the result
  | Most [Flow]                                  -- the highest
  | Cell [Flow]                                  -- a new cell with these in it
  | Element Flow [Flow]                          -- what is read out of the first one; the others for their calls
  | Match (Maybe String) Flow Bool [([String], Flow)]   -- the scrutinee (a variable, or an expression), is it a struct?, the arms


type Found = [((CloneId, Int), Int)]             -- a level above 0 that a call passes to a parameter


type Live = Set.Set String


-- | `caps`: the captured variables of the clones; `kinds`: kind and number of parameters
flowOf :: Map.Map CloneId [(String, Class)] -> Map.Map CloneId (DefKind, Int) -> MExpr -> Flow
flowOf caps kinds body = fst (flow Set.empty body)
  where
    -- the arrays that the body updates: an element read from one of them may be moved out of it (S6, TAKE; the update uses the array
    -- again). Any other element has the array's count beside its own, unless the array dies with the read
    updated = updates Set.empty body
    updates set e =
      let here = case mNode e of
            MCall h args | MKernel name _ <- mNode h, Just i <- lookup name updateKernels, i < length args, MLocal t <- mNode (args !! i) -> Set.insert t set
            _ -> set
      in List.foldl' updates here (children e)
    capsOf c = Set.fromList (map fst (Map.findWithDefault [] c caps))
    -- `live`: the variables used after the expression. The result: the flow, and the variables that the expression uses
    -- (the names of Firmiana.Mono.Free.freeVars)
    flow :: Live -> MExpr -> (Flow, Live)
    flow live e =
      case mNode e of
        MLit _ -> (Level 0, Set.empty)
        MCtor _ _ _ -> (Level 0, Set.empty)
        MKernel _ _ -> (Level 0, Set.empty)
        MLocal n -> (if refClass (mRep e) && not (Set.member n live) then Var n else Level 0, Set.singleton n)
        MGlobal c -> (Level (case Map.lookup c kinds of { Just (Value, _) -> 0; _ -> 2 }), capsOf c)
        MCall h args ->
          let (fs, used) = inOrder live args
              (fh, usedH) = flow live h
              used' = Set.union usedH used
          in
          case mNode h of
            MGlobal c | Just (Function, n) <- Map.lookup c kinds, n == length args -> (Call c (zip (map (refClass . mRep) args) fs), used')
            MKernel name _
              | kernelResultBorrowed name -> (Element (source live args fs) (calling fs), used')
              | otherwise -> (if isJust (appCell e) then cell args fs else after fs (Level 2), used')
            MCtor _ _ _ -> (cell args fs, used')
            _ -> (after (fh : fs) (Level 2), used')
        MIf bs f ->
          let end = flow live f
              step (c, b) (conds, arms, rest) =
                let (fb, usedB) = flow live b
                    here = Set.union usedB rest
                    (fc, usedC) = flow (Set.union live here) c
                in (fc : conds, fb : arms, Set.union usedC here)
              (cs, as, used) = foldr step ([], [fst end], snd end) bs
          in (after cs (Most as), used)
        MLetVal n v b ->
          let (fb, usedB) = flow live b
              rest = Set.delete n usedB
              (fv, usedV) = flow (Set.union live rest) v
          in (bind n fv fb, Set.union usedV rest)
        MSeq a b ->
          let (fb, usedB) = flow live b
              (fa, usedA) = flow (Set.union live usedB) a
          in (after [fa] fb, Set.union usedA usedB)
        MCase s bs ->
          let arms = [ (vs, fb, List.foldl' (flip Set.delete) usedB vs) | (p, b) <- bs, let vs = map fst (patBinders p), let (fb, usedB) = flow live b ]
              rest = Set.unions [ u | (_, _, u) <- arms ]
              (fs, usedS) = flow (Set.union live rest) s
              isStruct = case mRep s of { CStruct _ -> True; _ -> False }
          in (Match (case mNode s of { MLocal n -> Just n; _ -> Nothing }) fs isStruct [ (vs, fb) | (vs, fb, _) <- arms ], Set.union usedS rest)
        MAccess r _ _ -> flow live r
        MTuple xs -> struct (inOrder live xs)
        MRecord fs -> struct (inOrder live (map snd fs))
        MList [] -> (Level 0, Set.empty)
        MList xs -> let (fs, used) = inOrder live xs in (cell xs fs, used)
        MLam ps b -> let (fb, used) = flow live b in (after [fb] (Level 2), List.foldl' (flip (Set.delete . fst)) used ps)
        _ -> let (fs, used) = inOrder live (children e) in (after fs (Level 2), used)
    -- each with the later ones after it
    inOrder live xs =
      foldr (\x (fs, used) -> let (f, u) = flow (Set.union live used) x in (f : fs, Set.union u used)) ([], Set.empty) xs
    struct (fs, used) = (case calling fs of { [] | all isZero fs -> Level 0; _ -> Most fs }, used)
    isZero f = case f of { Level 0 -> True; _ -> False }
    -- a new cell; a struct in a field is in a box of its own
    cell args fs = if any (isBox . mRep) args then after fs (Level 2) else Cell fs
    isBox c = case c of { CStruct _ -> True; _ -> False }
    source live args fs =
      case args of
        [_, a] | MLocal t <- mNode a -> if Set.member t updated || not (Set.member t live) then Var t else Level 0
        _ -> Most fs
    bind n v b =
      case b of
        Level _ -> after [v] b
        _ -> Bind n v b


-- | only those that can have a call in them
calling :: [Flow] -> [Flow]
calling = filter (\f -> case f of { Level _ -> False; Var _ -> False; _ -> True })


after :: [Flow] -> Flow -> Flow
after fs f =
  case calling fs of
    [] -> f
    some -> After some f


-- | the level of the result, and what the calls pass (put before `found0`). `results`: the levels of the results of the clones;
-- `start`: the levels of the parameters; `captured`: that of a variable that nothing in the body binds
levels :: (CloneId -> Int) -> Int -> Map.Map String Int -> Flow -> (Int, Found)
levels results captured start flow0 = go start flow0 []
  where
    levelOf env n = Map.findWithDefault captured n env
    go env flow found =
      case flow of
        Level l -> (l, found)
        Var n -> (levelOf env n, found)
        Bind n v b -> let (l, xs) = go env v found in go (Map.insert n l env) b xs
        After fs f -> go env f (calls env fs found)
        Call c args ->
          let pass (i, (counted, a)) xs = let (l, ys) = go env a xs in if counted && l > 0 then ((c, i), l) : ys else ys
          in (results c, foldr pass found (zip [0 ..] args))
        Most fs -> most env fs found
        Cell fs -> let (l, xs) = most env fs found in (if l > 0 then 2 else 1, xs)
        Element f fs -> let (l, _) = go env f [] in (if l == 2 then 2 else 0, calls env fs found)
        Match name s isStruct arms ->
          let (l, xs) = go env s found
              -- the owner of the pattern variables may be used in a branch: on a path where it is not (S6) they get its counts
              from = maybe l (levelOf env) name
              inside = if isStruct then from else if from == 2 then 2 else 0
          in List.foldl' (\(m, ys) (vs, b) -> let (k, zs) = go (List.foldl' (\x v -> Map.insert v inside x) env vs) b ys in (max m k, zs)) (0, xs) arms
    calls env fs found = List.foldl' (\xs f -> snd (go env f xs)) found fs
    most env fs found = List.foldl' (\(m, xs) f -> let (k, ys) = go env f xs in (max m k, ys)) (0, found) fs
