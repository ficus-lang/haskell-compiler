{-# OPTIONS_GHC -Wall #-}
module Firmiana.Mono.CGen.PatLoad
  ( volatileOn
  , fieldLoad
  , skipLoad
  , armLoad
  , usedNames
  )
  where


-- REUSE-2, slice 2d (docs/notes/REUSE-2.md, section 5): the load of a pattern variable out of a matched cell.
--
-- A function that rebuilds a node stores its fields one by one (8 bytes each). The caller that matches the result loads two
-- neighbouring fields; GCC's SLP vectorizer makes one 16 byte load of them when both go on into neighbouring fields of a new
-- cell, and a 16 byte load cannot be forwarded from two 8 byte stores that are still in the store buffer: it waits for them
-- (37 to 41% of the samples of rbtree's `ins`). So the load of an 8 byte field into a pattern variable is a volatile read,
--
--     fmn_ref v_a = (*(fmn_ref volatile *)&((fmn_o_ppi *)(s_1))->r0);
--
-- which a compiler must make as it is written, one access of that width: C99, for any compiler, and only for these loads (the
-- flag `-fno-tree-slp-vectorize` for the whole file costs n-body 13%). A volatile read is never removed, so a variable that the
-- branch does not use gets no load at all (`skipLoad`). `FIRMIANA_NO_VOLATILE_LOADS=1` gives the C of before.
--
-- Slice 2c (docs/notes/REUSE-2-REVIEW.md, the deriv loss): the stall needs a new cell that takes the fields, so only a branch that stores
-- a pattern variable of its own into a new cell has volatile loads (`armLoad`). In a walk that only reads (`Add f g -> count f + count g`)
-- they cost instructions, as `g` cannot be loaded after the first call. `FIRMIANA_NO_VOLATILE_ARMS=1`: in every branch, as slice 2d did.


import qualified Data.List as List
import qualified Data.Map.Strict as Map
import Data.Maybe (isJust)
import qualified Data.Set as Set
import Firmiana.DevBuild (production)
import Firmiana.Mono.Class
import Firmiana.Mono.Ir
import Firmiana.Mono.Layout (classType)
import Firmiana.Mono.Reuse (appCell)
import System.Environment (lookupEnv)
import System.IO.Unsafe (unsafePerformIO)


volatileOn :: () -> Bool
volatileOn () =
  production () && volatileOnEnv


{-# NOINLINE volatileOnEnv #-}
volatileOnEnv :: Bool
volatileOnEnv = unsafePerformIO (fmap (/= Just "1") (lookupEnv "FIRMIANA_NO_VOLATILE_LOADS"))


-- | the C expression that reads a field of class `fc` of a matched cell for the argument pattern `q`; `path` is the plain read.
-- Only a variable of the field's own class is loaded as it is; every other pattern goes on into the field (tests, inner fields,
-- a struct taken out of its box) and reads it more than once.
fieldLoad :: Class -> MPat -> String -> String
fieldLoad fc q path =
  if volatileOn () && wide fc && mpRep q == fc && isVar (mpNode q)
    then volatileHead ++ classType fc ++ volatileCast ++ path ++ ")"
    else path
  where
    wide c = c == CRef || c == CI64 || c == CF64
    isVar node = case node of { PVar _ -> True; _ -> False }


volatileHead :: String
volatileHead = "(*("


volatileCast :: String
volatileCast = " volatile *)&"


-- | is this the load of a pattern variable that is left out? `used` are the names the branch uses (`usedNames`)
skipLoad :: Set.Set String -> String -> String -> Bool
skipLoad used n path =
  List.isPrefixOf volatileHead path && List.isInfixOf volatileCast path && not (Set.member n used)


armsOn :: () -> Bool
armsOn () =
  production () && armsOnEnv


{-# NOINLINE armsOnEnv #-}
armsOnEnv :: Bool
armsOnEnv = unsafePerformIO (fmap (/= Just "1") (lookupEnv "FIRMIANA_NO_VOLATILE_ARMS"))


-- | the load as the branch `body` with the pattern variables `ns` makes it: a volatile one becomes the plain read again when the branch
-- builds no cell from them. (Applied to `ns` and `body` it is asked once for each variable: `building` is computed once.)
armLoad :: [String] -> MExpr -> String -> String
armLoad ns body =
  if not (volatileOn ()) || not (armsOn ()) || building then id else plain
  where
    building = stores (Set.fromList ns) body
    plain path =
      if List.isPrefixOf volatileHead path then afterCast (drop (length volatileHead) path) else path
    -- `T volatile *)&READ)` to `READ`
    afterCast s =
      case s of
        [] -> []
        _ : rest -> if List.isPrefixOf volatileCast s then init (drop (length volatileCast) s) else afterCast rest


-- | does the expression build a cell (a constructor, a cons, a list) with one of the variables in a field? A struct in a field is a
-- cell of its own (its box), so its components count
stores :: Set.Set String -> MExpr -> Bool
stores ns e =
  case mNode e of
    MCall _ args | isJust (appCell e) -> any field args || any (stores ns) args
    MList xs -> any field xs || any (stores ns) xs
    _ -> any (stores ns) (children e)
  where
    field x =
      case mNode x of
        MLocal n -> Set.member n ns
        MDup _ b -> field b
        MDrop _ b -> field b
        MOwn b -> field b
        MTuple xs -> any field xs
        MRecord fs -> any (field . snd) fs
        _ -> False


-- | every local name the C of an expression can mention: the variables it names (in any scope: a name bound again inside counts
-- too, which only keeps a load), the captured variables of the lifted clones it refers to, and the names in the nodes of the
-- Rc pass
usedNames :: Map.Map CloneId [(String, Class)] -> MExpr -> Set.Set String
usedNames caps e0 = go e0 Set.empty
  where
    go e acc =
      let below = foldr go acc (children e)
          names ns = foldr Set.insert below ns
      in
      case mNode e of
        MLocal n -> Set.insert n acc
        MGlobal c -> foldr Set.insert acc (map fst (Map.findWithDefault [] c caps))
        MDup vs _ -> names (map fst vs)
        MDrop vs _ -> names (map fst vs)
        MUnpack s _ bs _ -> names (s : [ v | (v, _, _) <- bs ])
        MSpec s _ bs mt _ -> names (s : maybe [] (\t -> [t]) mt ++ [ v | (v, _, _) <- bs ])
        MReuse t _ _ -> names [t]
        MFreeTok t _ -> names [t]
        _ -> below
