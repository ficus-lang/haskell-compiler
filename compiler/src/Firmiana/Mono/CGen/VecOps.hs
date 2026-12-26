{-# OPTIONS_GHC -Wall #-}
{-# LANGUAGE PatternGuards #-}
-- | VEC-OPS (bench/notes/FIRMIANA-RUST.md, FIRMIANA-SIEVE requests 1 and 2). Both act on the C text only: the guard analyses
-- (RangeGuardCheck, StrideGuardCheck) match the same IR as before. FIRMIANA_NO_VECOPS=1 turns both off.
--
-- 1. `0 <= i && i < Vector.length v` (the test of `get` and `update`, `indexTest`) is one unsigned comparison: a length is
--    never negative, so `(uint64_t)i < (uint64_t)len` is the same test.
--
-- 2. The copy loop. A self tail loop of exactly this shape, with `read si src` an `unsafeGet`, a `Maybe.withDefault d
--    (Vector.get si src)`, or a function that is one of these,
--
--        f src si di n dst = if n > 0 then f src (si + 1) (di + 1) (n - 1) (Vector.set di (read si src) dst) else ...
--
--    (parameters in any order, further ones passed on unchanged) gets a `memcpy` before its head when the whole range is inside
--    both vectors, they differ, and `dst` has one owner. The parameters are then what n turns would have left (si + n, di + n,
--    0), and the loop runs its exit branch: what it drops and returns is what it did before. Otherwise the loop runs unchanged.
--    Elements are scalars (no counts).
module Firmiana.Mono.CGen.VecOps
  ( vecOpsEnabled
  , unsignedTest
  , copyLoop
  )
  where


import qualified Data.List as List
import qualified Data.Map as Map
import System.Environment (lookupEnv)
import System.IO.Unsafe (unsafePerformIO)

import Firmiana.DevBuild (production)
import Firmiana.Mono.CGen.CText (localName)
import Firmiana.Mono.Class
import Firmiana.Mono.Ir
import Firmiana.Mono.Kernel (vectorKernelId)
import Firmiana.Mono.RangeGuardCheck (indexTest, intKernel)


vecOpsEnabled :: () -> Bool
vecOpsEnabled () =
  production () && vecOpsEnabledEnv


{-# NOINLINE vecOpsEnabledEnv #-}
vecOpsEnabledEnv :: Bool
vecOpsEnabledEnv = unsafePerformIO (fmap (/= Just "1") (lookupEnv "FIRMIANA_NO_VECOPS"))


-- | the index and the length of a range test that one unsigned comparison makes
unsignedTest :: MExpr -> Maybe (MExpr, MExpr)
unsignedTest e
  | vecOpsEnabled ()
  , Just (i, _) <- indexTest e
  , MIf [(_, b)] _ <- mNode e
  , Just [_, len] <- intKernel "lt" b = Just (i, len)
  | otherwise = Nothing


-- | the lines that stand before the head of a copy loop
copyLoop :: Map.Map CloneId MDef -> MDef -> Maybe [String]
copyLoop clones d
  | vecOpsEnabled ()
  , mdKind d == Function
  , Just (MExpr _ (MIf [(test, again)] _)) <- mdBody d
  , Just [MExpr _ (MLocal n), zero] <- intKernel "gt" test
  , isInt 0 zero
  , MCall (MExpr _ (MGlobal self)) args <- mNode again
  , self == mdClone d
  , length args == length params
  , n `elem` params
  , [(dst, (di, value))] <- [ (p, s) | (p, a) <- zip params args, Just s <- [setOf p a] ]
  , scalar (mRep value)
  , Just (MExpr _ (MLocal si), MExpr _ (MLocal src)) <- readOf clones value
  , List.nub [n, si, di, src, dst] == [n, si, di, src, dst]
  , all (`elem` params) [si, di, src]
  , and [ moved p a | (p, a) <- zip params args, p /= dst, let moved = step n si di ]
  = Just (guard (localName n) (localName si) (localName di) (localName src) (localName dst))
  | otherwise = Nothing
  where
    params = map fst (mdParams d)

    step n si di p a
      | p == n = one "sub" p a
      | p == si || p == di = one "add" p a
      | otherwise = isLocal p a
    one op p a = case intKernel op a of
      Just [x, y] -> isLocal p x && isInt 1 y
      _ -> False

    -- the argument for `p` is `Vector.set di value p`: (di, value)
    setOf p a =
      case mNode a of
        MCall (MExpr _ (MKernel k _)) [MExpr _ (MLocal di), x, v] | k == vectorKernelId "set", isLocal p v -> Just (di, x)
        _ -> Nothing

    scalar c = c `elem` [CI64, CF64, CU32, CEnum]

    guard n si di src dst =
      [ "/* vecops: the copy loop as one memcpy when the whole range is in bounds */"
      , "if (" ++ n ++ " > 0 && " ++ si ++ " >= 0 && " ++ di ++ " >= 0 && " ++ src ++ " != " ++ dst
          ++ " && " ++ si ++ " <= FMN_VECTOR_LEN(" ++ src ++ ") - " ++ n
          ++ " && " ++ di ++ " <= FMN_VECTOR_LEN(" ++ dst ++ ") - " ++ n ++ " && FMN_VECTOR_SOLE(" ++ dst ++ ")) {"
      , "  memcpy(fmn_vector_elem(" ++ dst ++ ", " ++ di ++ "), fmn_vector_elem(" ++ src ++ ", " ++ si ++ "), (size_t)" ++ n
          ++ " * FMN_VECTOR(" ++ dst ++ ")->esize);"
      , "  FMN_STAT(fmn_n_inplace += " ++ n ++ ");"
      , "  " ++ si ++ " += " ++ n ++ "; " ++ di ++ " += " ++ n ++ "; " ++ n ++ " = 0;"
      , "}"
      ]


isLocal :: String -> MExpr -> Bool
isLocal n e = case mNode e of { MLocal m -> m == n; _ -> False }


isInt :: Integer -> MExpr -> Bool
isInt k e = case mNode e of { MLit (LInt j) -> toInteger j == k; _ -> False }


-- | (index, vector) of an expression that is `v[i]` whenever `0 <= i < length v`: an `unsafeGet`, the read with a default (as it
-- is written, or as the inliner leaves it), or a call of a function whose body is one of these two
readOf :: Map.Map CloneId MDef -> MExpr -> Maybe (MExpr, MExpr)
readOf clones e =
  case mNode e of
    MCall (MExpr _ (MKernel k _)) [i, v] | k == vectorKernelId "unsafeGet" -> Just (i, v)
    MCall (MExpr _ (MGlobal g)) args
      | Just r <- getDefault clones e -> Just r
      | Just h <- Map.lookup g clones
      , Just body <- mdBody h
      , length args == length (mdParams h)
      , Just (MExpr _ (MLocal i), MExpr _ (MLocal v)) <- own (uncounted body)
      , Just ai <- lookup i (zip (map fst (mdParams h)) args)
      , Just av <- lookup v (zip (map fst (mdParams h)) args) -> Just (ai, av)
    _ -> inlinedRead e
  where
    own body = case getDefault clones body of
      Just r -> Just r
      Nothing -> inlinedRead body


-- | `if 0 <= i && i < length v then unsafeGet i v else d`, with `let`s around the parts. Every `let` that is passed over is
-- quiet (no effect: skipping it with the loop loses nothing) and so is `d`.
inlinedRead :: MExpr -> Maybe (MExpr, MExpr)
inlinedRead e
  | (bs1, env, MExpr _ (MIf [(test, yes)] dflt)) <- resolved [] [] e
  , (bs2, _, t) <- resolved [] env test
  , Just (i, v) <- indexTest t
  , (bs3, _, MExpr _ (MCall (MExpr _ (MKernel k _)) [ri, rv])) <- resolved [] env yes
  , k == vectorKernelId "unsafeGet"
  , MLocal ni <- mNode i, isLocal ni ri
  , MLocal nv <- mNode v, isLocal nv rv
  , (bs4, _, d) <- resolved [] env dflt
  , quietAtom d
  , all quiet (bs1 ++ bs2 ++ bs3 ++ bs4) = Just (i, v)
  | otherwise = Nothing
  where
    -- the expression behind `let`s and the names they give: (the values bound on the way, the names in scope, the expression)
    resolved bound env x =
      case mNode (uncounted x) of
        MLetVal n val b -> resolved (val : bound) ((n, val) : env) b
        MLocal n | Just val <- lookup n env -> resolved bound (filter ((/= n) . fst) env) val
        _ -> (bound, env, uncounted x)

    quietAtom a =
      case mNode (uncounted a) of
        MLit _ -> True
        MLocal _ -> True
        MGlobal _ -> True
        MCall (MExpr _ (MKernel k _)) [MExpr _ (MLit _)] -> k == "elm/core:Basics.negate"
        _ -> False

    quiet a =
      quietAtom a ||
      case mNode (uncounted a) of
        MCall (MExpr _ (MKernel k _)) [_, _] -> k == vectorKernelId "unsafeGet"
        MIf _ _ -> case indexTest (uncounted a) of { Just _ -> True; Nothing -> case inlinedRead a of { Just _ -> True; Nothing -> False } }
        MLetVal _ val b -> quiet val && quiet b
        _ -> False


-- | `Maybe.withDefault d (Vector.get i v)`, both told by their bodies: (i, v). `d` is a literal or a local, so it does nothing.
getDefault :: Map.Map CloneId MDef -> MExpr -> Maybe (MExpr, MExpr)
getDefault clones e
  | MCall (MExpr _ (MGlobal w)) [dflt, inner] <- mNode e
  , pureAtom dflt
  , isWithDefault w
  , MCall (MExpr _ (MGlobal g)) [i, v] <- mNode inner
  , isGet g = Just (i, v)
  | otherwise = Nothing
  where
    pureAtom a = case mNode a of { MLit _ -> True; MLocal _ -> True; _ -> False }
    clone c = do h <- Map.lookup c clones
                 body <- mdBody h
                 return (map fst (mdParams h), uncounted body)

    -- `case m of Just x -> x; _ -> default`
    isWithDefault w
      | Just ([_, m], MExpr _ (MCase scrut bs)) <- clone w
      , isLocal m scrut
      = or [ isLocal x (uncounted b) | (MPat _ (PCtor "Just" _ [MPat _ (PVar x)]), b) <- bs ]
      | otherwise = False

    -- `if 0 <= i && i < length v then Just (unsafeGet i v) else ..`
    isGet g
      | Just ([pi_, pv], MExpr _ (MIf [(test, yes)] _)) <- clone g
      , Just (ti, tv) <- indexTest test
      , isLocal pi_ ti, isLocal pv tv
      , MCall (MExpr _ (MCtor "Just" _ _)) [x] <- mNode (uncounted yes)
      , MCall (MExpr _ (MKernel k _)) [ri, rv] <- mNode (uncounted x)
      = k == vectorKernelId "unsafeGet" && isLocal pi_ ri && isLocal pv rv
      | otherwise = False


-- | an expression without the count operations around it
uncounted :: MExpr -> MExpr
uncounted e =
  case mNode e of
    MDup _ b -> uncounted b
    MDrop _ b -> uncounted b
    MSpec _ _ _ _ b -> uncounted b
    MFreeTok _ b -> uncounted b
    MOwn b -> uncounted b                   -- of a scalar: nothing
    _ -> e
