{-# OPTIONS_GHC -Wall #-}
{-# LANGUAGE PatternGuards #-}
module Firmiana.Mono.CGen.ClosureSlots
  ( signatures
  , unflat
  , entered
  , enteredClones
  , slotsOf
  , returned
  , outOfLine
  )
  where


-- CLO-RET slice 2 (docs/notes/CLO-RET.md, Firmiana.Mono.UnboxClosure): the typed entries of closures that return a custom type as slots.
--
-- The closure's `fnr` and `ownr` call the worker of its clone and return the slots; `fn` and `own` make the cell of them with the type's
-- `box`, so either way gives the same value. `unflat (f x)` is the tested call of CGen.ClosureRet: the slots of `fnr`, or `unflat` of the
-- cell that `fmn_ap<n>` returned. A number per (arguments, type) goes on from those of the tuple and record results.


import Control.Monad (forM)
import Control.Monad.State.Strict (gets)
import Data.Char (isAlphaNum)
import qualified Data.List as List
import qualified Data.Map.Strict as Map
import qualified Data.Set as Set

import Firmiana.Mono.Class
import Firmiana.Mono.Ir
import Firmiana.Mono.Kernel (applyOwnKernel)
import Firmiana.Mono.Layout (classType)

import Firmiana.Mono.CGen.Base (G(..), CG, Info(..), emit, scoped, declare, fresh, failWith, isFunction)
import Firmiana.Mono.CGen.CText (functionName)


-- | `used`: the numbers taken by ClosureRet.signatures; `closures`: the clones used as values
signatures :: Info -> Int -> [MDef] -> Map.Map (Int, Int) Int
signatures info used closures =
  Map.fromList (zip (Set.toList pairs) [used + 1 ..])
  where pairs = Set.fromList [ (length (mdParams d), ty) | d <- closures, Just (_, ty) <- [Map.lookup (mdClone d) (scWorkers (iSlots info))] ]


-- | a clone that takes a cell apart into slots, and the number of its type
unflat :: Info -> CloneId -> Maybe (MDef, Int)
unflat info c =
  do  ty <- Map.lookup c (scUnflat (iSlots info))
      d <- Map.lookup c (iClones info)
      return (d, ty)


-- | the clone that the entries of a closure with slots call, the closure's rsig, and the C function that makes the cell
entered :: Info -> MDef -> CG (Maybe (MDef, Int, String))
entered info d =
  case Map.lookup (mdClone d) (scWorkers (iSlots info)) of
    Nothing -> return Nothing
    Just (w, ty) ->
      do  sig <- gets (Map.lookup (length (mdParams d), ty) . gSlots)
          case (Map.lookup w (iClones info), sig, Map.lookup ty (scBox (iSlots info)) >>= \b -> Map.lookup b (iClones info)) of
            (Just worker, Just s, Just box) -> return (Just (worker, s, functionName box))
            _ -> failWith "internal: a closure with slots without its worker, its number or its box" >> return Nothing


-- | the clones that typed entries call: of each closure with one its worker or itself, and the twin of that
enteredClones :: Info -> [MDef] -> CG [MDef]
enteredClones info closures =
  fmap concat $ forM closures $ \d ->
    do  slots <- entered info d
        rets <- gets gRets
        let target = maybe d (\(w, _, _) -> w) slots
            typed = maybe (Map.member (length (mdParams d), mdResult d) rets) (const True) slots
        return (if typed then target : [ t | Just c <- [mdTwin target], Just t <- [Map.lookup c (iClones info)] ] else [])


-- | version C (Firmiana.Mono.UnboxVersionC): the returned value `v`; slots of more than 16 bytes in a variable are written field by field. GCC
-- on x86 aligns such a variable to 16 bytes, more than the result, so it does not build it in the caller's place; it copies it with a 16
-- byte load over the two 8 byte stores of the function called, which waits for both to leave the store buffer (calc: 35% of its cycles).
-- Smaller slots are returned in registers and stay as they are.
returned :: Info -> Class -> String -> String
returned info c v =
  case c of
    CStruct fs | Set.member c (scFlat (iSlots info)), bytes fs > 16, all isIdent v -> "(" ++ classType c ++ "){ " ++ List.intercalate ", " [ v ++ ".f" ++ show i | (i, _) <- zip [0 :: Int ..] fs ] ++ " }"
    _ -> v
  where
    isIdent ch = isAlphaNum ch || ch == '_'
    bytes = List.foldl' (\off f -> let a = size f in ((off + a - 1) `div` a) * a + a) (0 :: Int)
    size f = case f of { CRef -> 8; CI64 -> 8; CF64 -> 8; CU32 -> 4; _ -> 1 }


-- | version C: `unflat` is the way for closures without a typed entry: not a copy of it in every call (it would also keep GCC from
-- building the slots of the typed call in place)
outOfLine :: Info -> CloneId -> Bool
outOfLine info c = not (Set.null (scFlat (iSlots info))) && Map.member c (scUnflat (iSlots info))


-- | writes a tested call: own, rsig, the function value, the arguments
type SlotsCall = Bool -> Int -> MExpr -> [MExpr] -> CG String


-- | the slots of `e`, the argument of the clone `d` (`unflat`). The counted program has around the call the drops of what the call only
-- borrows and the values its arguments need: they stay where they are. `callSlots own sig f args` writes the tested call; `lastSlots` the
-- same where nothing comes after it (the same function, or CGen.ClosureTail's in tail position).
slotsOf :: Info -> (MExpr -> CG String) -> SlotsCall -> SlotsCall -> MDef -> Int -> MExpr -> CG String
slotsOf info gen callSlots lastSlots d ty = goWith lastSlots
  where
    res = classType (mdResult d)
    goWith call e =
      case mNode e of
        MLetVal n v b
          | Just vs <- dropsOnly n b ->
              do  r <- goWith callSlots v
                  t <- fresh "us"
                  emit (res ++ " " ++ t ++ " = " ++ r ++ ";")
                  counts (MDrop vs)
                  return t
          | otherwise ->
              do  v' <- gen v
                  scoped $
                    do  x <- declare n
                        emit (classType (mRep v) ++ " " ++ x ++ " = " ++ v' ++ ";")
                        goWith call b
        MDup vs b -> counts (MDup vs) >> goWith call b
        MDrop vs b -> counts (MDrop vs) >> goWith call b
        MCall (MExpr _ (MKernel k _)) (f : args) | k == applyOwnKernel -> slotsCall call True e f args
        MCall h args | isValue h -> slotsCall call False e h args
        _ -> cellOf e
    counts node = gen (MExpr CUnit (node (MExpr CUnit (MLit LUnit)))) >> return ()
    cellOf e = gen e >>= \v -> return (functionName d ++ "(" ++ v ++ ")")
    slotsCall call own e f args =
      do  sig <- gets (Map.lookup (length args, ty) . gSlots)
          maybe (cellOf e) (\s -> call own s f args) sig
    isValue h =
      case mNode h of
        MKernel _ _ -> False
        MCtor _ _ _ -> False
        MGlobal c | Just x <- Map.lookup c (iClones info) -> not (isFunction x)
        _ -> True
    -- `let n = call in drop ..; n`
    dropsOnly n b =
      case mNode b of
        MDrop vs b' -> fmap (vs ++) (dropsOnly n b')
        MLocal n' | n' == n -> Just []
        _ -> Nothing
