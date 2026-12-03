{-# OPTIONS_GHC -Wall #-}
{-# LANGUAGE PatternGuards #-}
module Ficus.Mono.Rc
  ( rcProgram
  , rcProgramStats
  , rcMutate
  , rcMutateSplit
  , rcMutateS6
  , rcMutateView
  , rcMutateUnpack
  )
  where


-- Ficus, stage (iv) slice S2: the Rc pass (docs/STAGE4-PLAN.md, section 3). Mono to Mono: it adds `MDup`, `MDrop` and `MOwn`
-- so that every reference is counted exactly once, Perceus style, with these conventions (v0: every parameter is owned):
--
--   * every expression yields an OWNED value: its consumer must consume the count (store it, pass it to an owned parameter,
--     return it, or drop it);
--   * an owned local variable is consumed by its last use (a "move", no instruction) and `dup`'d by every earlier use;
--   * a variable that is dead is dropped as early as possible: at the entry of the first expression that does not use it,
--     which is the start of a branch when it is dead only in that branch (this is what makes the result garbage free);
--   * a struct variable holds one count on each reference component and is dup'd and dropped as a whole (components are not
--     tracked separately yet);
--   * a pattern variable is a view into the scrutinee: when the branch uses it, it is dup'd at the start of the branch (so it is
--     owned like any other variable) and the scrutinee is dropped there when it is dead;
--   * kernel arguments are consumed (`o`) or borrowed (`b`) by the signature table (Ficus.Mono.Kernel); a borrowed argument that is
--     not a variable is bound to a temporary that is dropped after the call, and an owned variable whose last use is a borrowed
--     argument is dropped after the call;
--   * the captured variables of a lifted function are passed by the caller and stay borrowed in the callee; a closure object takes
--     a count on each captured reference;
--   * `MOwn e` is for an expression that only *looks at* something that stays alive (a static object, a global value, a field of a
--     struct, an element of an array): it adds the count.
--
-- Evaluation order is the one the C generator uses (arguments left to right, `let` in order, `&&` and `||` lazy: they are
-- rewritten to `if` here, so that the pass sees that the second operand is conditional).
-- The independent checker of the result is Ficus.Mono.RcCheck.


import Control.Monad (when)
import Control.Monad.State.Strict (evalState, execState, get, gets, modify', put)
import qualified Data.List as List
import qualified Data.Map.Strict as Map
import qualified Data.Set as Set
import Ficus.Mono.Borrow
import Ficus.Mono.Free
import Ficus.Mono.Ir
import Ficus.Mono.LeafSplit (SplitFacts(..), leafSplitOn)

import Ficus.Mono.Rc.Base (RS(..), RM, Ctx(..))
import Ficus.Mono.Rc.Mutate (rcMutate, rcMutateS6, rcMutateSplit, rcMutateView, rcMutateUnpack)
import Ficus.Mono.Rc.Walk (rc)



-- | the program with counts; the root (`main = Platform.worker ...`) is left alone
rcProgram :: MProgram -> Either [String] MProgram
rcProgram = fst . rcProgramStats


-- | the program with counts, and (E1p) the splits per clone: (clone, definition name, number of splits), clones without a split left out
rcProgramStats :: MProgram -> (Either [String] MProgram, [(CloneId, String, Int)])
rcProgramStats program0 =
  let clones = inferBorrow (mpUnions program0) (mpMain program0) (mpClones program0)
      program = program0 { mpClones = clones }
      caps = captures clones
      byId = Map.fromList [ (mdClone d, d) | d <- clones ]
      ctx = Ctx byId caps (ownCtx caps clones) Map.empty Map.empty Set.empty Set.empty (SplitFacts caps byId) leafSplitOn
      (clones', errs, splits) =
        evalState (do { cs <- mapM (rcDef ctx (mpMain program)) clones; es <- gets rsErrors; sp <- gets rsSplits; return (cs, es, sp) })
                  (RS 0 [] "" (CloneId 0) 0 [])
      stats = [ (c, n, length g) | g@((c, n) : _) <- List.group (reverse splits) ]
  in (if null errs then Right program { mpClones = clones' } else Left (reverse errs), stats)


rcDef :: Ctx -> Maybe CloneId -> MDef -> RM MDef
rcDef ctx root d =
  case mdBody d of
    Just body | Just (mdClone d) /= root ->
      do  modify' (\s -> s { rsWhere = mdName d, rsClone = mdClone d })
          let ownedCaps = if mdCapsOwned d then [ (n, c) | (n, c) <- Map.findWithDefault [] (mdClone d) (cCaps ctx), refClass c ] else []   -- a twin (Ficus.Mono.Twin)
          let env = Map.fromList ([ (n, c) | ((n, c), o) <- zip (mdParams d) (paramOwns d), refClass c, o == Owned ] ++ ownedCaps)
          let ctx' = ctx { cTwinCaps = Set.fromList (map fst ownedCaps) }
          s0 <- get
          body' <- rc ctx' env Set.empty body
          -- E1p: a clone with a split may use more or fewer `fresh` names; the counter goes on from where the pass without the split
          -- would have left it, so that the rc_N names of every other clone are those of the pass without the split
          s1 <- get
          when (length (rsSplits s1) /= length (rsSplits s0)) $
            put s1 { rsN = rsN (execState (rc ctx' { cSplit = False } env Set.empty body) s0) }
          return d { mdBody = Just body' }
    _ -> return d
