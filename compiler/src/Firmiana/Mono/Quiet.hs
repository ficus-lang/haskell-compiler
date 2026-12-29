{-# OPTIONS_GHC -Wall #-}
module Firmiana.Mono.Quiet
  ( quietExpr
  , firstOrderKernel
  , isDebug
  )
  where


-- Firmiana, INLINE-q: which expressions are quiet, that is, may be left unevaluated when their value is not needed (rule (T) of
-- Firmiana.Mono.Inline evaluates a tuple component after the first only when the earlier components match). Quiet means: nothing is
-- printed (`Debug.log`), no cell of the self-hosted compiler is read or written (Firmiana.Mono.Cell), nothing crashes (`Debug.todo`, `==` on functions), and no function that is not known to be quiet is called.
--
-- Before INLINE-q a function passed as a value (`String.map loud s`, `String.foldl count 0 s`, a parameter `h` in `String.map h s`,
-- `identity >> loud`) counted as quiet, so rule (T) dropped the output of `Debug.log` and the crash of `Debug.todo` or of `==` on two
-- different functions that Elm gives (firmiana-tests/inlineq). The rules now:
--
--   * a clone used as a value (not called) is quiet only when it is in the quiet set (its body is quiet);
--   * a kernel on the first-order list below (it never calls an argument and never fails on a function) checks its arguments as
--     any other expression;
--   * any other kernel (higher order: `String.map`, `Elm.JsArray.foldl`, ..; `Basics.eq` and `neq`, which crash on functions;
--     anything not listed) is quiet only when each argument of class ref is a quiet function value (a quiet clone, a kernel other
--     than `Debug.*`) or is built right there (a literal, list, tuple, record or constructor application); a local or the result
--     of a call may be a function that prints, or a function compared with `==`.


import qualified Data.List as List
import qualified Data.Set as Set

import Firmiana.Mono.Cell (isCellKernel)
import Firmiana.Mono.Class (Class(..))
import Firmiana.Mono.Ir
import Firmiana.Mono.StrAppend (isStrGrown)


-- | an expression that prints nothing, does not crash and calls no unknown function (so it may be skipped when its value is not
-- needed); `qs` is the set of quiet clones
quietExpr :: Set.Set CloneId -> MExpr -> Bool
quietExpr qs e =
  case mNode e of
    MCall f args ->
      case mNode f of
        MKernel k _
          | isDebug k || isCellKernel k -> False
          | firstOrderKernel k -> all (quietExpr qs) args
          | otherwise -> all (\a -> quietExpr qs a && (mRep a /= CRef || builtOrQuietFn a)) args
        MCtor _ _ _ -> all (quietExpr qs) args
        MGlobal c -> Set.member c qs && all (quietExpr qs) args
        _ -> False
    MKernel k _ -> not (isDebug k || isCellKernel k)
    MGlobal c -> Set.member c qs
    MLam _ _ -> False
    _ -> all (quietExpr qs) (children e)
  where
    builtOrQuietFn a =
      case mNode a of
        MGlobal c -> Set.member c qs
        MKernel k _ -> not (isDebug k || isCellKernel k)
        MLit _ -> True
        MList _ -> True
        MTuple _ -> True
        MRecord _ -> True
        MCall (MExpr _ (MCtor _ _ _)) _ -> True
        _ -> False


isDebug :: String -> Bool
isDebug k = "Debug." `List.isInfixOf` k


-- | a kernel that calls none of its arguments and fails on no function value: its arguments may be any quiet expressions.
-- (`Basics.eq`, `Basics.neq` are not here: they crash on two different functions, as Elm does.) The forms of `++` and `String.join` that the
-- Rc pass makes are such kernels too (Firmiana.Mono.Reenter asks after that pass).
firstOrderKernel :: String -> Bool
firstOrderKernel k =
  isStrGrown k ||
  case List.stripPrefix "elm/core:" k of
    Just rest ->
      case break (== '.') (reverse rest) of
        (revName, '.' : revModule) ->
          let m = reverse revModule
              n = reverse revName
          in case m of
               "Basics" -> n `notElem` ["eq", "neq"]
               "Bitwise" -> True
               "Char" -> True
               "String" -> n `notElem` ["map", "filter", "any", "all", "foldl", "foldr"]
               "Elm.JsArray" -> n `notElem` ["initialize", "foldl", "foldr", "map", "indexedMap"]
               "List" -> n == "cons"
               "Utf8" -> True
               _ -> False
        _ -> False
    Nothing -> False
