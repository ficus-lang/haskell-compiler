{-# OPTIONS_GHC -Wall #-}
{-# LANGUAGE PatternGuards #-}
module Firmiana.Mono.NestRead
  ( nestReadOn
  , nested
  , withoutAliases
  , operandReads
  )
  where


-- NEST-1 (docs/notes/NEST-1.md): the update of a record inside a record. A part of Firmiana.Mono.ReadOrder.
--
--     { o | bag = add x o.bag, turns = o.turns + 1 }
--
-- The record `o.bag` lies in a cell of its own (a box). `add` consumes it: its fields get a count each, and while `o` is alive the box
-- holds them too, so the Vector in it has two owners and `add` copies it. The leaf split does not help: `o.bag` is not a leaf of `o`.
-- Here the other fields are read first, and `o.bag` is the last use of `o`: the box is freed before the call, the Vector has one owner.
--
--     let _ro0 = o.turns in { bag = add x o.bag, turns = _ro0 + 1 }
--
-- The rule (`operandReads`), for the operands of one expression: an operand consumes a place that is reached through a box; then every use of
-- the VARIABLE `o` in the later operands must be a read that can be moved, and nothing after the expression may need `o`. A path (`o.turns`,
-- `o.a.b`: fields of a variable only) can be moved from anywhere, also out of a branch, and is read once for all its uses: it costs a load,
-- and a count when it is a reference. Any other read moves as in ReadOrder: total, and evaluated whenever the expression is.
-- An update binds the old record to another name (`let _up = o in { bag = .., turns = _up.turns }`): `withoutAliases` puts the variable itself
-- there first, or `o` would seem to have no use after `o.bag`.
--
-- When one use cannot be moved (the whole of `o`, a reference that lies in what is consumed, a captured variable) nothing moves.
-- Firmiana.Mono.ReadOrderCheck checks the result. FIRMIANA_NO_NESTREAD=1 turns the rule off.


import qualified Data.List as List
import qualified Data.Map.Strict as Map
import qualified Data.Set as Set
import System.Environment (lookupEnv)
import System.IO.Unsafe (unsafePerformIO)

import Firmiana.Mono.Class
import Firmiana.Mono.Free (freeVars, patBinders, refClass)
import Firmiana.Mono.Ir
import Firmiana.Mono.IterState (mapNode, rebuildFrom)
import Firmiana.Mono.ReadOrderBase


{-# NOINLINE nestReadOn #-}
nestReadOn :: Bool
nestReadOn = unsafePerformIO (fmap (/= Just "1") (lookupEnv "FIRMIANA_NO_NESTREAD"))


-- | is there something for these rules in the expression?
nested :: Fx -> MExpr -> Bool
nested fx e = fxNest fx && go e
  where
    go x = opensBox x || any go (children x)


-- | the read of a record that lies in a cell of its own: the field has the class of a reference, the read that of the record
opensBox :: MExpr -> Bool
opensBox e =
  case mNode e of
    MAccess r _ i | CStruct fs <- mRep r, CStruct _ <- mRep e -> take 1 (drop i fs) == [CRef]
    _ -> False


-- | the places that are read out of a box
boxes :: MExpr -> [Place]
boxes e = [ p | opensBox e, Just p <- [placeOf e] ] ++ concatMap boxes (children e)


-- | `let x = y in b` is `b` with y for x, where b reads only fields of x, binds neither name again and has no function that captures x
withoutAliases :: Fx -> MExpr -> MExpr
withoutAliases fx e =
  case mNode e of
    MLetVal x (MExpr _ (MLocal y)) b | x /= y, onlyFields x y b -> withoutAliases fx (renamed x y b)
    _ -> e { mNode = mapNode (withoutAliases fx) (mNode e) }
  where
    onlyFields x y b =
      case mNode b of
        MLocal n -> n /= x
        MAccess (MExpr _ (MLocal _)) _ _ -> True
        MGlobal c -> x `notElem` map fst (Map.findWithDefault [] c (fxCaps fx))
        MLetVal n v b' -> n /= x && n /= y && onlyFields x y v && onlyFields x y b'
        MLam _ _ -> False
        MCase s bs -> onlyFields x y s && and [ onlyFields x y b' && all (\(n, _) -> n /= x && n /= y) (patBinders q) | (q, b') <- bs ]
        _ -> all (onlyFields x y) (children b)
    renamed x y b =
      case mNode b of
        MLocal n | n == x -> b { mNode = MLocal y }
        _ -> b { mNode = mapNode (renamed x y) (mNode b) }


-- | a consumed place, and the place whose uses must go: the variable that holds the box
type Goal = (Place, Place)


throughBox :: MExpr -> [Place] -> [Goal]
throughBox x ps =
  let bs = boxes x in [ (rootOf p, p) | p <- ps, any (\b -> b == p || inside b p) bs ]


-- | is the second place a part of the first?
inside :: Place -> Place -> Bool
inside a b = List.isPrefixOf (a ++ " ") b


-- | as ReadOrder.moveReads: the reads to move in front of the operands, and the operands without them
operandReads :: Fx -> Env -> ([MExpr] -> MExpr) -> [MExpr] -> Int -> [MExpr] -> (Int, [(String, MExpr)], [MExpr])
operandReads fx env whole after n xs
  | not (fxNest fx) || null (drop 1 xs) || not (any (nested fx) xs) = (n, [], xs)
  | otherwise =
      case attempts [] xs of
        Just (Moved n1 binds _, xs1) ->
          let (n2, more, xs2) = operandReads fx env whole after n1 xs1
          in (n2, reverse binds ++ more, xs2)
        Nothing -> (n, [], xs)
  where
    attempts _ [] = Nothing
    attempts before (x : rest) =
      let taken = consumedAt fx whole (reverse before) x rest
      in case firstJust [ attempt before rest g | nested fx x, g <- throughBox x taken, any (uses fx (fst g)) rest ] of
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
