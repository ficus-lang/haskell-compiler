{-# OPTIONS_GHC -Wall #-}
{-# LANGUAGE PatternGuards #-}
module Firmiana.Mono.UnboxBoxedField
  ( bindsStructFromRef
  , boxedUsesOnly
  , dropAliasesOf
  , matchSwitch
  )
  where

-- T5-E1: a case on a worker call (Firmiana.Mono.Unbox, rule 2) whose pattern binds a variable of a struct class (a record, a tuple) to a
-- field that the layout holds as a reference: the field's type is a type variable (`Just r` of `Maybe a`), so the constructor holds the
-- struct boxed. The site took the reference as the struct's first leaf and filled the other leaves with fmn_nul0 (a record of a function
-- field, called: a crash; found by the translated compiler's `Terminal.app`, `T5.List.find` over its commands). Such a site keeps the
-- call of the wrapper, which builds the cell and matches it as before.

--
-- CLO-RET 4: the other way round, a reference pattern variable where the layout holds a struct (`boxedUsesOnly`). Unbox makes the variable
-- the struct, which is right where every use may be a struct that the generator boxes. Any other use (the variable is the result of a
-- generic function, say) was an internal error; now the field is held as a reference in the layout (Firmiana.Mono.UnboxCapture).
-- Firmiana.Mono.InlineMatch makes such sites: `Maybe.map List.singleton (g x)`. Its switch is here because UnboxCapture reads it too.

import System.Environment (lookupEnv)
import System.IO.Unsafe (unsafePerformIO)

import Firmiana.Mono.Class
import Firmiana.Mono.Ir
import Firmiana.Mono.IterState (mapNode)


{-# NOINLINE matchSwitch #-}
matchSwitch :: Bool
matchSwitch = unsafePerformIO (fmap (/= Just "1") (lookupEnv "FIRMIANA_NO_INLINEMATCH"))


-- | every use of the variable, or of an alias of it, is an argument of a call or an element of a tuple, a record or a list
boxedUsesOnly :: String -> MExpr -> Bool
boxedUsesOnly v e0 = go (dropAliasesOf v e0)
  where
    go e =
      case mNode e of
        MCall h as -> go h && all arg as
        MTuple xs -> all arg xs
        MList xs -> all arg xs
        MRecord fs -> all (arg . snd) fs
        MLocal x -> x /= v
        MLetVal n x b -> go x && (n == v || go b)
        MLam ps b -> go b || v `elem` map fst ps
        _ -> all go (children e)
    arg a = case mNode a of { MLocal _ -> True; _ -> go a }


-- | `let y = x in b` (an alias that Inline left) becomes b with x for y, transitively
dropAliasesOf :: String -> MExpr -> MExpr
dropAliasesOf x = go []
  where
    go as e =
      case mNode e of
        MLetVal y v b | MLocal z <- mNode v, z == x || z `elem` as -> go (y : as) b
        MLocal y | y `elem` as -> e { mNode = MLocal x }
        _ -> e { mNode = mapNode (go as) (mNode e) }


-- | the alternatives as (constructor tag, the classes of its pattern variables), and the field classes of a tag in the layout
bindsStructFromRef :: (Int -> Maybe [Class]) -> [(Maybe Int, [Maybe Class])] -> Bool
bindsStructFromRef fieldsOf alts =
  or [ isStruct c && fc == CRef
     | (Just t, vars) <- alts, Just fs <- [fieldsOf t], (Just c, fc) <- zip vars fs ]
  where
    isStruct c = case c of { CStruct _ -> True; _ -> False }
