{-# OPTIONS_GHC -Wall #-}
{-# LANGUAGE PatternGuards #-}
module Firmiana.Mono.NestRead
  ( nestReadOn
  , letReadOn
  , nested
  , worth
  , plainRead
  , withoutAliases
  , operandReads
  , letReads
  )
  where


-- NEST-1 (docs/notes/NEST-1.md): the update of a record inside a record, and the reads after a `let`. A part of Firmiana.Mono.ReadOrder.
--
--     { o | bag = add x o.bag, turns = o.turns + 1 }
--
-- The record `o.bag` lies in a cell of its own (a box). `add` consumes it: its fields get a count each, and while `o` is alive the box
-- holds them too, so the Vector in it has two owners and `add` copies it. The leaf split does not help: `o.bag` is not a leaf of `o`.
-- Here the other fields are read first, and `o.bag` is the last use of `o`: the box is freed before the call, the Vector has one owner.
--
--     let _ro0 = o.turns in { bag = add x o.bag, turns = _ro0 + 1 }
--
-- Rule 1 (`operandReads`), for the operands of one expression: an operand consumes a place that is reached through a box; then every use of
-- the VARIABLE `o` in the later operands must be a read that can be moved, and nothing after the expression may need `o`. A path (`o.turns`,
-- `o.a.b`: fields of a variable only) can be moved from anywhere, also out of a branch, and is read once for all its uses: it costs a load,
-- and a count when it is a reference. Any other read moves as in ReadOrder: total, and evaluated whenever the expression is.
-- Rule 2 (`letReads`), the same across `let x = v in b` and `case v of ..`: `v` consumes, the uses are in `b` or in the branches. There
-- also for a place that is no box, as in ReadOrder: `let w = push x v in ( w, length v )`. And `plainRead`: the update of every field of `r`
-- is the new record after the evaluation of `r` (`MSeq r ..`). When `r` is a variable or a path the evaluation does nothing, but it was a
-- use of the whole of `r`: it goes.
--
-- An update binds the old record to another name (`let _up = o in { bag = .., turns = _up.turns }`): `withoutAliases` puts the variable itself
-- there first, or `o` would seem to have no use after `o.bag`. It also takes away the evaluation for nothing (rule 2).
--
-- When one use cannot be moved (the whole of `o`, a reference that lies in what is consumed, a captured variable) nothing moves.
-- Firmiana.Mono.ReadOrderCheck checks the result. FIRMIANA_NO_NESTREAD=1 turns rule 1 off, FIRMIANA_NO_LETREAD=1 rule 2.


import qualified Data.List as List
import qualified Data.Map.Strict as Map
import qualified Data.Set as Set
import System.Environment (lookupEnv)
import System.IO.Unsafe (unsafePerformIO)

import Firmiana.Mono.Borrow (viewRoot)
import Firmiana.Mono.Class
import Firmiana.Mono.Free (freeVars, patBinders, refClass)
import Firmiana.Mono.Ir
import Firmiana.Mono.IterState (mapNode, rebuildFrom)
import Firmiana.Mono.ReadOrderBase


{-# NOINLINE nestReadOn #-}
nestReadOn :: Bool
nestReadOn = unsafePerformIO (fmap (/= Just "1") (lookupEnv "FIRMIANA_NO_NESTREAD"))


{-# NOINLINE letReadOn #-}
letReadOn :: Bool
letReadOn = unsafePerformIO (fmap (/= Just "1") (lookupEnv "FIRMIANA_NO_LETREAD"))


-- | is there something for these rules in the expression?
nested :: Fx -> MExpr -> Bool
nested fx e = (fxNest fx || fxLets fx) && go e
  where
    go x = opensBox x || (fxLets fx && plainRead x) || any go (children x)


-- | is there something for ReadOrder or for these rules in the expression (`reads_` or `nested`, in one walk)?
worth :: Fx -> MExpr -> Bool
worth fx = go
  where
    boxed = fxNest fx || fxLets fx
    go x = readsHere fx x || (boxed && opensBox x) || (fxLets fx && plainRead x) || any go (children x)


-- | the evaluation of a variable or a path for nothing, then an expression
plainRead :: MExpr -> Bool
plainRead e =
  case mNode e of
    MSeq a _ -> viewRoot a /= Nothing
    _ -> False


-- | the read of a record that lies in a cell of its own: the field has the class of a reference, the read that of the record
opensBox :: MExpr -> Bool
opensBox e =
  case mNode e of
    MAccess r _ i | CStruct fs <- mRep r, CStruct _ <- mRep e -> take 1 (drop i fs) == [CRef]
    _ -> False


-- | the places that are read out of a box
boxes :: MExpr -> [Place]
boxes e = [ p | opensBox e, Just p <- [placeOf e] ] ++ concatMap boxes (children e)


-- | `let x = y in b` is `b` with y for x, where b reads only fields of x, at the class that y is read at, binds neither name again and has
-- no function that captures x
withoutAliases :: Fx -> MExpr -> MExpr
withoutAliases fx e =
  case mNode e of
    MLetVal x (MExpr c (MLocal y)) b | x /= y, onlyFields c x y b -> withoutAliases fx (renamed x y b)
    MSeq _ b | fxLets fx, plainRead e -> withoutAliases fx b
    _ -> e { mNode = mapNode (withoutAliases fx) (mNode e) }
  where
    onlyFields k x y b =
      case mNode b of
        MLocal n -> n /= x
        MAccess (MExpr k' (MLocal n)) _ _ -> n /= x || k' == k
        MGlobal c -> x `notElem` map fst (Map.findWithDefault [] c (fxCaps fx))
        MLetVal n v b' -> n /= x && n /= y && onlyFields k x y v && onlyFields k x y b'
        MLam _ _ -> False
        MCase s bs -> onlyFields k x y s && and [ onlyFields k x y b' && all (\(n, _) -> n /= x && n /= y) (patBinders q) | (q, b') <- bs ]
        _ -> all (onlyFields k x y) (children b)
    renamed x y b =
      case mNode b of
        MLocal n | n == x -> b { mNode = MLocal y }
        _ -> b { mNode = mapNode (renamed x y) (mNode b) }


-- | a consumed place, and the place whose uses must go: the variable that holds the box
type Goal = (Place, Place)


throughBox :: MExpr -> [Place] -> [Goal]
throughBox x ps =
  let bs = boxes x in if null bs then [] else [ (rootOf p, p) | p <- ps, any (\b -> b == p || inside b p) bs ]


-- | is the second place a part of the first?
inside :: Place -> Place -> Bool
inside a b = List.isPrefixOf (a ++ " ") b


-- RULE 1


-- | as ReadOrder.moveReads: the reads to move in front of the operands, and the operands without them
operandReads :: Fx -> Env -> ([MExpr] -> MExpr) -> [MExpr] -> Int -> [MExpr] -> (Int, [(String, MExpr)], [MExpr])
operandReads fx env whole after n xs
  | not (fxNest fx) || null (drop 1 xs) = (n, [], xs)
  | otherwise =
      case attempts [] xs of
        Just (Moved n1 binds _, xs1) ->
          let (n2, more, xs2) = operandReads fx env whole after n1 xs1
          in (n2, reverse binds ++ more, xs2)
        Nothing -> (n, [], xs)
  where
    attempts _ [] = Nothing
    attempts _ [_] = Nothing
    attempts before (x : rest) =
      let taken = consumedAt fx whole (reverse before) x rest
      in case firstJust [ attempt before rest g | g <- throughBox x taken, Map.member (rootOf (fst g)) env, any (uses fx (fst g)) rest ] of
           Just (m, rest') -> Just (m, reverse before ++ x : rest')
           Nothing -> attempts (x : before) rest
    attempt before rest goal@(t, p)
      | any (keeps p t before rest) before || not (diesAfter fx env after rest t) = Nothing
      | otherwise = moveAll fx goal (Moved n [] Map.empty) [ (True, Set.empty, x) | x <- rest ]
    -- an earlier operand that is a use of the variable as it is: only looked at (then it is held until the call), or with a part of `p` in it
    keeps p t before rest o =
      case placeOf o of
        Just q | heldBy o, overlap t q -> overlap p q || not (q `elem` consumed fx (whole (reverse (map (other o) before) ++ map blank (o : rest))))
        _ -> False
    other o y = if placeOf y == placeOf o then y else blank y


-- RULE 2


-- | `let x = v in b` or `case v of ..`: the reads to move in front of it, and the expression without them
letReads :: Fx -> Env -> [MExpr] -> Int -> MExpr -> (Int, [(String, MExpr)], MExpr)
letReads fx env later n e
  | not (fxLets fx) = (n, [], e)
  | otherwise =
      case mNode e of
        MLetVal x v b -> across v [(True, Set.singleton x, b)] (consumes [x] b)
        MCase s bs | not (isLocal s) ->
          across s [ (null (drop 1 bs), Set.fromList (map fst (patBinders p)), b) | (p, b) <- bs ]
                   (or [ consumes (map fst (patBinders p)) b | (p, b) <- bs ])
        _ -> (n, [], e)
  where
    isLocal s = case mNode s of { MLocal _ -> True; _ -> False }
    consumes names b = any ((`elem` names) . rootOf) (consumed fx b)
    -- `v` alone (`let b = o.bag`) is a reason only when the value is consumed later. This runs at every `let`: what looks only at `v` comes
    -- first, then a use in the bodies (it ends at the first), and what walks through the bodies last
    across v bodies later' =
          let taken = consumed fx v
              rest = [ b | (_, _, b) <- bodies ]
              goals = [ g | g <- throughBox v taken ++ (if viewRoot v == Nothing then [ (p, p) | p <- taken ] else [])
                          , Map.member (rootOf (fst g)) env, any (uses fx (fst g)) rest ]
              reason = not (null goals) && (viewRoot v == Nothing || later') && (nested fx v || any (reads_ fx) rest)
          in case (if reason then firstJust [ attempt g bodies rest | g <- goals ] else Nothing) of
               Just (Moved n1 binds _, rest') ->
                 let (n2, more, e') = letReads fx env later n1 e { mNode = rebuildFrom (mNode e) (v : rest') }
                 in (n2, reverse binds ++ more, e')
               Nothing -> (n, [], e)
    attempt goal@(t, p) bodies rest
      | not (diesAfter fx env later rest t) = Nothing
      | otherwise =
          case moveAll fx goal (Moved n [] Map.empty) bodies of
            Just r@(Moved _ binds _, _) | t /= p || any (\(_, b) -> viewRoot b == Nothing) binds -> Just r
            _ -> Nothing


-- MOVING


-- | the next free number, the reads moved so far (the last one first), and the name of each path among them, by the place and the class
-- it is read at: `o.bag` is the box where it is only put into another record, else the record in it
data Moved = Moved Int [(String, MExpr)] (Map.Map (Place, String) String)


-- | the expressions without their uses of the goal's place. For each: is it evaluated whenever the whole is, and the variables bound around it
moveAll :: Fx -> Goal -> Moved -> [(Bool, Set.Set String, MExpr)] -> Maybe (Moved, [MExpr])
moveAll fx goal m xs =
  case xs of
    [] -> Just (m, [])
    (always, names, x) : rest ->
      case move fx goal always names m x of
        Nothing -> Nothing
        Just (m1, x') ->
          case moveAll fx goal m1 rest of
            Nothing -> Nothing
            Just (m2, rest') -> Just (m2, x' : rest')


move :: Fx -> Goal -> Bool -> Set.Set String -> Moved -> MExpr -> Maybe (Moved, MExpr)
move fx goal@(t, p) always names m@(Moved n binds paths) e
  | not (uses fx t e) = Just (m, e)
  | Just q <- placeOf e = if inside t q && not (Set.member (rootOf q) names) && not (refClass (mRep e) && overlap p q) then Just (path q) else Nothing
  | always, readsWhole, movable = Just (Moved (n + 1) ((readName n, e) : binds) paths, var n)
  | otherwise =
      case parts of
        Nothing -> Nothing
        Just flags ->
          case moveAll fx goal m (zipWith (\(a, ns) x -> (a, ns, x)) flags (children e)) of
            Just (m', xs) -> Just (m', e { mNode = rebuildFrom (mNode e) xs })
            Nothing -> Nothing
  where
    var k = e { mNode = MLocal (readName k) }
    path q =
      case Map.lookup (q, classText (mRep e)) paths of
        Just x -> (m, e { mNode = MLocal x })
        Nothing -> (Moved (n + 1) ((readName n, e) : binds) (Map.insert (q, classText (mRep e)) (readName n) paths), var n)
    -- moved as it is: it looks at a reference (`length o.items`), which would get a count of its own if only the path moved
    readsWhole =
      case mNode e of
        MCall h args | isCtor h || isLazy h -> False
                     | otherwise -> any (\a -> heldBy a && uses fx t a) args
        MIf _ _ -> usesRef
        MCase _ _ -> usesRef
        _ -> False
    usesRef = or [ refClass c && overlap t q | (q, c) <- Map.toList (freeVars (fxCaps fx) (placed e)) ]
    movable = total fx [] e && not (any (overlap p) (consumed fx e)) && not (any (`Set.member` names) (Map.keys (freeVars (fxCaps fx) e)))
    isCtor h = case mNode h of { MCtor _ _ _ -> True; _ -> False }
    -- each part of the expression: always evaluated? the variables bound around it
    parts =
      case mNode e of
        MCall h [_, _] | isLazy h -> Just [(always, names), (always, names), (False, names)]
        MCall _ _ -> same
        MTuple _ -> same
        MList _ -> same
        MRecord _ -> same
        MAccess _ _ _ -> same
        MSeq _ _ -> same
        MIf _ _ -> Just ((always, names) : map (const (False, names)) (drop 1 (children e)))
        MLetVal x _ _ -> Just [(always, names), (always, Set.insert x names)]
        MCase _ bs -> Just ((always, names) : [ (always && null (drop 1 bs), List.foldl' (flip Set.insert) names (map fst (patBinders q))) | (q, _) <- bs ])
        _ -> Nothing
    same = Just (map (const (always, names)) (children e))
