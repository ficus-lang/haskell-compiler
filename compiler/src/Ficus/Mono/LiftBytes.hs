{-# OPTIONS_GHC -Wall #-}
{-# LANGUAGE PatternGuards #-}
module Ficus.Mono.LiftBytes
  ( heldSize
  , sizeLimit
  )
  where


-- R2c-small 1 (R2c finding 4): LIFT-const builds its values in `fic_init`, so an expression that is never reached at run time must not
-- be able to build a huge one. `d s = s ++ s`, `d8 s = d (d (d (d (d (d (d (d s)))))))`, `d8 (d8 (d8 (d8 (d8 "x"))))` is 2^40 bytes, and the
-- work limit (nodes) does not see it. `heldSize` estimates what an expression builds, as an upper bound: the bytes of the strings (literal
-- lengths, sums through `++` and the builders that are called) and one unit for each cell of a list; the pass refuses an expression
-- above `sizeLimit`. The builders are the non recursive functions of LiftConst, and the work limit has already been checked, so the
-- walk is bounded by it.


import qualified Data.Map.Strict as Map

import Ficus.Mono.Free (patVars)
import Ficus.Mono.Ir


-- | refuse above this (bytes of strings and cells of lists)
sizeLimit :: Integer
sizeLimit = 65536


cap :: Integer -> Integer
cap = min (2 ^ (40 :: Int))


-- | an upper bound of the size of what the closed expression builds (saturating at 2^40)
heldSize :: Map.Map CloneId MDef -> MExpr -> Integer
heldSize byId = size 3 (50 :: Int) Map.empty
  where
    -- `vfuel`: how many values are read through; `depth`: how many builders are called inside each other; `env`: the sizes of the locals
    size :: Int -> Int -> Map.Map String Integer -> MExpr -> Integer
    size vfuel depth env e =
      case mNode e of
        MLit (LString s) -> fromIntegral (length (concatMap utf8 s))
        MLit _ -> 0
        MLocal n -> Map.findWithDefault 0 n env
        -- a value read: built by `fic_init` before; its size counts a few levels down (a value that is a sum of values)
        MGlobal c
          | vfuel > 0, Just d <- Map.lookup c byId, mdKind d == Value, Just b <- mdBody d -> size (vfuel - 1) depth Map.empty b
          | otherwise -> 0
        MList xs -> cap (sum (map (\x -> 1 + sub x) xs))
        MLetVal n v b -> size vfuel depth (Map.insert n (sub v) env) b
        MCase s bs ->
          let sz = sub s
          in maximum (0 : [ size vfuel depth (foldr (\v m -> Map.insert v sz m) env (patVars p)) b | (p, b) <- bs ])
        MIf bs el -> maximum (sub el : [ sub b | (_, b) <- bs ])
        MCall h as -> call h (map sub as)
        MLam _ _ -> 0
        _ -> cap (sum (map sub (children e)))
      where
        sub = size vfuel depth env
        call h args =
          case mNode h of
            MGlobal f
              | depth > 0, Just d <- Map.lookup f byId, mdKind d == Function, Just b <- mdBody d, length args == length (mdParams d) ->
                  size vfuel (depth - 1) (Map.fromList (zip (map fst (mdParams d)) args)) b
              | otherwise -> cap (sum args)
            MKernel k _
              | k `elem` ["elm/core:Basics.append", "elm/core:String.append"] -> cap (sum args)
              | k == "elm/core:List.cons" || k == "elm/core:String.cons" -> cap (1 + sum args)
              | otherwise -> 0
            _ -> cap (sum args)
    -- the length in bytes of a character in UTF-8 (a literal is stored so), as a list of that many units
    utf8 c
      | n < 0x80 = [c]
      | n < 0x800 = [c, c]
      | n < 0x10000 = [c, c, c]
      | otherwise = [c, c, c, c]
      where n = fromEnum c
