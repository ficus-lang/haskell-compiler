{-# OPTIONS_GHC -Wall #-}
module Firmiana.Mono.Rc.LateArms
  ( lateArms
  , settle
  )
  where


-- Firmiana.Mono.Rc, REUSE-2 slice 2e (docs/notes/REUSE-2.md, section 7, rule E): the late drop specialization (S6) for each arm by itself.
--
--     removeHelp k dict =
--       case dict of
--         Node color key value left right ->
--           if k < key then .. Node color key value (removeHelp k left) right              -- `dict` is dead: a LATE arm
--           else removeHelpEQGT k (removeHelpPrepEQGT k dict color key value left right)   -- names both: a SETTLED arm
--
-- S6 leaves the pattern variables uncounted views until the scrutinee `r` dies, and specializes its drop there (`lateSpec`). It did
-- that only when no arm uses `r` together with a pattern variable (`lateOk`); one such arm made every arm count `left` and `right`,
-- and no cell was reused. Here such an arm settles by itself: at its start each pattern variable that it consumes gets its count and
-- the others become ordinary views of `r`, which is what S3 did at the start of the whole branch. The other arms are those of S6.
--
-- The counts are those of S3, moved down into the arms: an arm that does not consume a variable no longer counts it.
--
--   * `lateArms` decides, for a branch that `lateOk` refused: is there an arm where `r` is dead and a pattern variable is consumed?
--   * `settle` is asked at the start of every expression of the pass: must it settle here?
--
-- Off: `FIRMIANA_NO_REUSE_ARMS=1`.


import qualified Data.Map.Strict as Map
import qualified Data.Set as Set
import Firmiana.DevBuild (production)
import Firmiana.Mono.Borrow
import Firmiana.Mono.Class
import Firmiana.Mono.Free (refClass)
import Firmiana.Mono.Ir
import Firmiana.Mono.Reuse (Cell(..))
import Firmiana.Mono.ReuseTree (treesOn)
import System.Environment (lookupEnv)
import System.IO.Unsafe (unsafePerformIO)

import Firmiana.Mono.Rc.Base (Env, Live, Ctx(..), fvOf, fvNames)


armsOn :: () -> Bool
armsOn () =
  treesOn () && production () && armsOnEnv


{-# NOINLINE armsOnEnv #-}
armsOnEnv :: Bool
armsOnEnv = unsafePerformIO (fmap (\v -> v /= Just "1") (lookupEnv "FIRMIANA_NO_REUSE_ARMS"))


-- the reference variables of the cell's pattern
bindersOf :: Cell -> [(String, Class)]
bindersOf cell = [ (v, c) | (_, v, c) <- cellVars cell, refClass c ]


names :: Ctx -> MExpr -> String -> Bool
names ctx e n = Map.member n (fvOf ctx e)


-- does the expression name one of the pattern variables?
namesAny :: Ctx -> Set.Set String -> MExpr -> Bool
namesAny ctx bset e = any (\v -> Set.member v bset) (Map.keys (fvOf ctx e))


-- `r` is not named, and no pattern variable is consumed
quiet :: Ctx -> String -> Set.Set String -> MExpr -> Bool
quiet ctx r bset e = not (names ctx e r) && Set.null (Set.intersection bset (ownedVars (cOwn ctx) e))


-- The expression uses `r` and a pattern variable. Can that be left to its arms (or to the body of its `let`)? What is evaluated before
-- them must be quiet
passes :: Ctx -> String -> Set.Set String -> MExpr -> Bool
passes ctx r bset e =
  case mNode e of
    MIf ((c, _) : _) _ -> quiet ctx r bset c
    MLetVal _ v _ -> quiet ctx r bset v
    MSeq a _ -> quiet ctx r bset a
    MCase s _ ->
      case mNode s of
        MLocal n -> n /= r
        _ -> quiet ctx r bset s
    _ -> False


-- | is it worth it to specialize the drop of the scrutinee `r` (of the cell `cell`) in the arms of `body` where it is dead?
lateArms :: Ctx -> String -> Cell -> MExpr -> Bool
lateArms ctx r cell body = armsOn () && worth body
  where
    bset = Set.fromList (map fst (bindersOf cell))
    worth e
      | not (names ctx e r) = not (Set.null (Set.intersection bset (ownedVars (cOwn ctx) e)))
      | not (namesAny ctx bset e) = False
      | not (passes ctx r bset e) = False
      | otherwise =
          case mNode e of
            MIf ((_, b) : rest) f -> worth b || worth (if null rest then f else e { mNode = MIf rest f })
            MLetVal _ _ b -> worth b
            MSeq _ b -> worth b
            MCase _ bs -> any (worth . snd) bs
            _ -> False


-- | the pattern variables that take a count at the start of `e`, and the context after that, when `e` uses a scrutinee whose drop is late
-- together with its pattern variables and cannot leave it to its arms. (`r` is needed too when only a view of a view is used.)
settle :: Ctx -> Env -> Live -> MExpr -> Maybe (Ctx, [(String, Class)])
settle ctx env live e
  | not (armsOn ()) || Map.null (cLate ctx) = Nothing
  | otherwise =
      case [ (r, cell) | (r, cell) <- Map.toList (cLate ctx), Map.member r env, not (Set.member r live), Set.member r needed, here r cell ] of
        [] -> Nothing
        (r, cell) : _ ->
          let consumed = ownedVars (cOwn ctx) e
              binders = map fst (bindersOf cell)
              counted = [ (v, c) | (v, c) <- bindersOf cell, names ctx e v, Set.member v consumed ]
          in Just ( ctx { cLate = Map.delete r (cLate ctx)
                        , cDeferred = foldr Set.delete (cDeferred ctx) binders
                        , cViews = foldr (Map.delete . fst) (cViews ctx) counted }
                  , counted )
  where
    needed = fvNames ctx e
    here r cell =
      let bset = Set.fromList (map fst (bindersOf cell))
      in namesAny ctx bset e && not (passes ctx r bset e)
