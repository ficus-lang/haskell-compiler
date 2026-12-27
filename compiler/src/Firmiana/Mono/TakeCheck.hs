{-# OPTIONS_GHC -Wall #-}
{-# LANGUAGE PatternGuards #-}
module Firmiana.Mono.TakeCheck
  ( takeCheck
  )
  where


-- TAKE (S6, docs/STAGE4-S6.md; VEC-REC slice 3, docs/notes/VEC-REC.md), a part of Firmiana.Mono.RcCheck: `unsafeTake i a` moves the element
-- out of a unique array and leaves a placeholder at `i`. Nothing may see the placeholder:
--
--   * the take is the value of a `let`; `a` is a variable, `i` a variable or a literal;
--   * in the body of the `let` the array `a` may only be dropped, or be the array of an update at the same index with a stored value that
--     does not use `a`: `unsafeSet i _ a`, or for a Vector `set i _ a`. There is such an update. Any other occurrence (a read, a dup, an
--     argument, a capture by a closure or a lifted function) is an error;
--   * `set` leaves an array alone when the index is out of range: a take that one ends must stand where `0 <= i` and `i < length a` are
--     known from the conditions of the branches around it, for this `i` and this `a`.
--
-- A value is immutable and a name stands for one value in its scope, so a test of `i` and `a` holds as long as neither name is bound again;
-- an updated array has another name or none, and is not `a`. Nothing here is taken from the pass (Firmiana.Mono.Rc.TakeSet).


import qualified Data.Map.Strict as Map
import qualified Data.Set as Set
import Firmiana.Mono.Class
import Firmiana.Mono.Free (patBinders)
import Firmiana.Mono.Ir
import Firmiana.Mono.Kernel (isTakeKernel, setOfTake, vectorKernelId)
import Firmiana.Mono.RangeGuardCheck (intKernel, vecKernel)


-- | what is known of an index: a variable or a literal
data Index = Var String | Lit Integer
  deriving (Eq, Ord)


data Fact
  = NotNegative Index
  | Below Index String           -- below the length of this vector
  deriving (Eq, Ord)


type Facts = Set.Set Fact


indexOf :: MExpr -> Maybe Index
indexOf i = case mNode i of { MLocal n -> Just (Var n); MLit (LInt n) -> Just (Lit n); _ -> Nothing }


-- | the facts without those of names that are bound again
forget :: [String] -> Facts -> Facts
forget names = Set.filter (not . about)
  where
    about f = case f of { NotNegative i -> index i; Below i v -> index i || v `elem` names }
    index i = case i of { Var n -> n `elem` names; Lit _ -> False }


-- | what is known when the condition is true (`a && b` is `if a then b else False` after the Rc pass)
whenTrue :: MExpr -> Facts
whenTrue c =
  case mNode c of
    MIf [(a, b)] f | isFalse f -> Set.union (whenTrue a) (whenTrue b)
    MDup _ b -> whenTrue b
    MDrop _ b -> whenTrue b
    _ | Just [zero, i] <- intKernel "le" c, MLit (LInt 0) <- mNode zero, Just ix <- indexOf i -> Set.singleton (NotNegative ix)
      | Just [i, len] <- intKernel "lt" c, Just ix <- indexOf i, Just ("length", [v]) <- vecKernel len, MLocal n <- mNode v -> Set.singleton (Below ix n)
    _ -> Set.empty
  where
    isFalse e = case (mRep e, mNode e) of { (CEnum, MCtor "False" 0 _) -> True; (CEnum, MLit (LInt 0)) -> True; _ -> False }


inRange :: Facts -> Index -> String -> Bool
inRange facts ix v =
  Set.member (Below ix v) facts && (case ix of { Lit n -> n >= 0; Var _ -> Set.member (NotNegative ix) facts })


-- | the variables that an expression binds in each of its children
scopes :: MExpr -> [([String], MExpr)]
scopes e =
  case mNode e of
    MLetVal n v b -> [([], v), ([n], b)]
    MLam ps b -> [(map fst ps, b)]
    MCase s bs -> ([], s) : [ (map fst (patBinders p), b) | (p, b) <- bs ]
    MUnpack _ _ bs b -> [([ v | (v, _, _) <- bs ], b)]
    MSpec _ _ bs _ b -> [([ v | (v, _, _) <- bs ], b)]
    _ -> [ ([], x) | x <- children e ]


takeCheck :: Map.Map CloneId [(String, Class)] -> MExpr -> [String]
takeCheck caps = go Set.empty
  where
    go :: Facts -> MExpr -> [String]
    go facts e =
      case mNode e of
        MLetVal n v b
          | Just (setName, i, a) <- takeOf v ->
              (case (indexOf i, mNode a) of
                 (Just ix, MLocal t) ->
                   let closed = Closed setName (setName == vectorKernelId "unsafeSet") (inRange facts ix t) t
                       body = if n == t then [] else seen closed (if Var n == ix then Nothing else Just ix) b
                       ends = n /= t && closes closed b
                   in [ "after the take of an element of " ++ t ++ ": " ++ why | why <- body ++ [ "no update puts an element back" | not ends ] ]
                 _ -> ["a take whose array is not a variable, or whose index is not a variable or a literal"])
              ++ go (forget [n] facts) b
        MCall h _ | MKernel name _ <- mNode h, isTakeKernel name -> ["a take that is not the value of a let"]
        MKernel name _ | isTakeKernel name -> ["a take that is not called"]
        MIf bs f -> concat [ go facts c ++ go (Set.union (whenTrue c) facts) b | (c, b) <- bs ] ++ go facts f
        _ | Set.null facts -> concatMap (go facts) (children e)          -- nearly every node of a program: nothing to forget
          | otherwise -> concat [ go (forget vs facts) x | (vs, x) <- scopes e ]

    takeOf v = case mNode v of
      MCall h [i, a] | MKernel name _ <- mNode h, Just setName <- setOfTake name -> Just (setName, i, a)
      _ -> Nothing

    -- the occurrences of the array in `e` that could see the placeholder; `ix`: the index of the take, Nothing where its name is bound again
    seen :: Closed -> Maybe Index -> MExpr -> [String]
    seen k ix e =
      let t = array k
          inner = concat [ if t `elem` vs then [] else seen k (kept vs ix) x | (vs, x) <- scopes e ]
      in
      case mNode e of
        MLocal n -> [ "the array is read" | n == t ]
        MGlobal c -> [ "the array is captured" | t `elem` map fst (Map.findWithDefault [] c caps) ]
        MCall _ [j, x, _] | Just tested <- update k e ->
          [ "the array is updated at another index" | ix == Nothing || indexOf j /= ix ]
          ++ [ "no test around the take shows that the index of `set` is in range" | tested, not (proved k) ]
          ++ seen k ix j ++ seen k ix x
        MDup vs _ -> [ "the array is dup'd" | t `elem` map fst vs ] ++ inner
        MDrop _ _ -> inner                                         -- a drop does not look at the elements
        MUnpack s _ _ _ -> [ "the array is unpacked" | s == t ] ++ inner
        MSpec s _ _ _ _ -> [ "the array is specialized" | s == t ] ++ inner
        _ -> inner

    kept vs ix = case ix of { Just (Var n) | n `elem` vs -> Nothing; _ -> ix }

    closes :: Closed -> MExpr -> Bool
    closes k e = update k e /= Nothing || or [ closes k x | (vs, x) <- scopes e, not (array k `elem` vs) ]

    -- an update of the array that ends the take: does it test the index itself?
    update :: Closed -> MExpr -> Maybe Bool
    update k e =
      case mNode e of
        MCall h [_, _, a] | MKernel name _ <- mNode h, MLocal n <- mNode a, n == array k ->
          if name == untested k then Just False
          else if isVector k && name == vectorKernelId "set" then Just True
          else Nothing
        _ -> Nothing


-- | the array of a take and what may end it
data Closed =
  Closed
    { untested :: String         -- the update without a range test
    , isVector :: Bool           -- `Vector.set` may end it too,
    , proved :: Bool             -- if the index is known to be in range
    , array :: String
    }
