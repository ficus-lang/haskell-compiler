{-# OPTIONS_GHC -Wall #-}
{-# LANGUAGE PatternGuards #-}
module Firmiana.Mono.Rc.Top
  ( rcProgram
  , rcProgramStats
  , rcProgramStatsWith
  )
  where


-- Firmiana.Mono.Rc: the pass over a program and its definitions.


import Control.Monad.State.Strict (runState)
import qualified Data.List as List
import qualified Firmiana.Timings as Timings
import qualified Data.Map.Strict as Map
import qualified Data.Set as Set
import Firmiana.Mono.Borrow
import Firmiana.Mono.Class (Class)
import Firmiana.Mono.Free
import Firmiana.Mono.Ir
import Firmiana.Mono.Keep (keepProgram)
import Firmiana.Mono.LeafSplit (SplitFacts(..), leafSplitOn)
import Firmiana.Mono.ReadOrder (readOrder, readOrderOn)
import Firmiana.Mono.ReadOrderCheck (readOrderCheck)
import Firmiana.Mono.ReadOrderFault (readOrderFault)
import Firmiana.Mono.ReuseYield (freshClones)

import Firmiana.Mono.Rc.Base (RS(..), Ctx(..))
import Firmiana.Mono.Rc.Walk (rc)



-- | the program with counts; the root (`main = Platform.worker ...`) is left alone
rcProgram :: MProgram -> Either [String] MProgram
rcProgram = fst . rcProgramStats


-- | the program with counts, and (E1p) the splits per clone: (clone, definition name, number of splits), clones without a split left out
rcProgramStats :: MProgram -> (Either [String] MProgram, [(CloneId, String, Int)])
rcProgramStats = rcProgramStatsWith Nothing


-- | the same, with the n-th fault in the moved reads (`FIRMIANA_RC_MUTATE=oN`, Firmiana.Mono.ReadOrderFault), which the checker must reject
rcProgramStatsWith :: Maybe Int -> MProgram -> (Either [String] MProgram, [(CloneId, String, Int)])
rcProgramStatsWith fault program0 =
  let clones0 = Timings.timed "rc: borrow inference" (\_ -> inferBorrow (mpUnions program0) (mpMain program0) (mpClones program0))
      caps = captures clones0
      -- READ-ORDER: reads before the use that consumes the value, within one expression (Firmiana.Mono.ReadOrder), and their checker
      reordered = if readOrderOn then readOrder (mpMain program0) caps (ownCtx Set.empty caps clones0) clones0 else Map.empty
  in case maybe (Just reordered) (`readOrderFault` reordered) fault of
       Nothing -> (Left ["FIRMIANA_RC_MUTATE: there is no moved read fault number " ++ maybe "" show fault], [])
       Just moved ->
         case readOrderCheck caps clones0 moved of
           [] -> insertCounts program0 caps clones0 moved
           errs -> (Left errs, [])


-- the counts, in the clones with the bodies of `moved` in the place of theirs
insertCounts :: MProgram -> Map.Map CloneId [(String, Class)] -> [MDef] -> Map.Map CloneId MDef -> (Either [String] MProgram, [(CloneId, String, Int)])
insertCounts program0 caps clones0 moved =
  let clones = if Map.null moved then clones0 else [ Map.findWithDefault d (mdClone d) moved | d <- clones0 ]
      program = program0 { mpClones = clones }
      byId = Map.fromList [ (mdClone d, d) | d <- clones ]
      ctx = Ctx byId caps (ownCtx (freshClones clones) caps clones) Map.empty Map.empty Set.empty Set.empty (SplitFacts caps byId) leafSplitOn
      counted = [ rcDef ctx (mpMain program) d | d <- clones ]
      clones' = [ d | (d, _, _) <- counted ]
      errs = concat [ es | (_, es, _) <- counted ]
      splits = concat [ ss | (_, _, ss) <- counted ]
      stats = [ (c, n, length g) | g@((c, n) : _) <- List.group splits ]
  in (if null errs then Right (keepProgram program { mpClones = clones' }) else Left errs, stats)


-- | one clone with counts, the errors and the splits, both in order. The names `rc_N` and `_spN` count from 0 in each clone (CS-7), so
-- a clone does not depend on those before it
rcDef :: Ctx -> Maybe CloneId -> MDef -> (MDef, [String], [(CloneId, String)])
rcDef ctx root d =
  case mdBody d of
    Just body | Just (mdClone d) /= root ->
      let ownedCaps = if mdCapsOwned d then [ (n, c) | (n, c) <- Map.findWithDefault [] (mdClone d) (cCaps ctx), refClass c ] else []   -- a twin (Firmiana.Mono.Twin)
          env = Map.fromList ([ (n, c) | ((n, c), o) <- zip (mdParams d) (paramOwns d), refClass c, o == Owned ] ++ ownedCaps)
          (body', s) = runState (rc ctx { cTwinCaps = Set.fromList (map fst ownedCaps) } env Set.empty body) (RS 0 [] (mdName d) (mdClone d) 0 [])
      in (d { mdBody = Just body' }, reverse (rsErrors s), reverse (rsSplits s))
    _ -> (d, [], [])
