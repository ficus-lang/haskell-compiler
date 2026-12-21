{-# OPTIONS_GHC -Wall #-}
module Ficus.Mono.CGen.KnownFn
  ( withKnownLet
  , knownCharFn
  )
  where


-- Ficus, RT-PERF1 (part 2): `String.map f s` where f is a known function: a clone of type Char -> Char without captures, named right
-- in the call or by a local that a let binds to it. The Rc pass binds an argument that is not a local to a temporary
-- (`MLetVal rc_N (MOwn (MGlobal c)) ..`), so the generator remembers, for the body of such a let, which clone the temporary holds
-- (`gKnownFn`; only the names the Rc pass makes, `rc_N`, which no other binding reuses in a function). The call then gets the C
-- function of the clone, `fic_us_map_fn(f12_swap, s)`, a direct call instead of one through the closure; the closure value is still made
-- and dropped as before, so the counts do not change.


import Control.Monad.State.Strict (gets, modify')
import qualified Data.List as List
import qualified Data.Map.Strict as Map

import Ficus.Mono.CGen.Base (G(..), CG, Info(..), isFunction)
import Ficus.Mono.CGen.CText (functionName)
import Ficus.Mono.Class
import Ficus.Mono.Ir


-- | the clone that a value is: a global, or a global that is given a count
closureOf :: MExpr -> Maybe CloneId
closureOf e =
  case mNode e of
    MGlobal c -> Just c
    MOwn x -> closureOf x
    _ -> Nothing


-- | run the generation of the body of `let n = v`, with n known to be a clone when v is one (a binding of the same name to something else
-- forgets it); the facts of before the let are back afterwards
withKnownLet :: String -> MExpr -> CG a -> CG a
withKnownLet n v act =
  if List.isPrefixOf "rc_" n
    then
      do  before <- gets gKnownFn
          modify' (\g -> g { gKnownFn = case closureOf v of
                                          Just c -> Map.insert n c before
                                          Nothing -> Map.delete n before })
          r <- act
          modify' (\g -> g { gKnownFn = before })
          return r
    else act


-- | the C function to call for a function argument of String.map: Nothing unless the argument is a clone of one parameter of class
-- Char, result Char, and no captured variables
knownCharFn :: Info -> MExpr -> CG (Maybe String)
knownCharFn info f =
  do  env <- gets gKnownFn
      let named = case mNode f of
                    MLocal n -> Map.lookup n env
                    _ -> closureOf f
      return (named >>= pick)
  where
    pick c =
      case Map.lookup c (iClones info) of
        Just d ->
          if isFunction d && null (Map.findWithDefault [] c (iCaptured info)) && map snd (mdParams d) == [CU32] && mdResult d == CU32
            then Just (functionName d)
            else Nothing
        Nothing -> Nothing
