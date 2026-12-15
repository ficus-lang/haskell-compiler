{-# OPTIONS_GHC -Wall #-}
{-# LANGUAGE PatternGuards #-}
module Ficus.Mono.ReprCheck
  ( reprCheck
  )
  where


-- Ficus.Mono (DESTRUCT-poly): an independent check of the specializer's output, and of the program that the optimizing passes give
-- the Rc pass: a local variable is used at the representation class it is bound at.
--
-- Every `MLocal` carries the class of the use, every binder (parameter, let, pattern variable) the class of the binding; the
-- two come from different types (the node of the use, the node of the pattern or definition) and the C generator trusts them.
-- Where they differ the C reads a variable as something else: gcc refuses a struct for another, a reference for an Int is a
-- crash, and an Int for a Float is converted in silence (a wrong result): reviews/R2c-soundness.md, findings 1 to 3.
--
-- A lifted clone (a local function or lambda) sees the variables of the place that refers to it, so it is walked from there,
-- with the variables in scope. One walk over every clone that main reaches: linear in the size of the program.
--
-- Not seen here: the classes of the parameters and the result inside a function value (a closure is a reference whatever it
-- takes), and those of the fields behind a reference.


import Control.Monad (forM_, unless)
import Control.Monad.State.Strict (State, execState, gets, modify')
import qualified Data.Map.Strict as Map
import qualified Data.Set as Set

import Ficus.Mono.Class
import Ficus.Mono.Free (patBinders)
import Ficus.Mono.Ir


data W =
  W
    { _visited :: Set.Set CloneId
    , _found :: [String]           -- reversed
    }


-- | the variables used at another class than they are bound at (or not bound at all), one message each
reprCheck :: MProgram -> [String]
reprCheck program =
  reverse (_found (execState (mapM_ top (mpClones program)) (W Set.empty [])))
  where
    byId = Map.fromList [ (mdClone d, d) | d <- mpClones program ]

    top d =
      case mdLifted d of
        Nothing -> clone Map.empty d
        Just _ -> return ()                      -- from the place that refers to it

    clone :: Map.Map String Class -> MDef -> State W ()
    clone scope d =
      do  seen <- gets (Set.member (mdClone d) . _visited)
          unless seen $
            do  modify' (\w -> w { _visited = Set.insert (mdClone d) (_visited w) })
                mapM_ (walk d (bindAll (mdParams d) scope)) (mdBody d)

    walk :: MDef -> Map.Map String Class -> MExpr -> State W ()
    walk d scope e =
      case mNode e of
        MLocal n ->
          case Map.lookup n scope of
            Just c | c == mRep e -> return ()
                   | otherwise -> found d ("the variable `" ++ n ++ "` is bound as " ++ classText c ++ " and used as " ++ classText (mRep e))
            Nothing -> found d ("the variable `" ++ n ++ "` is not bound where it is used")
        MGlobal c | Just callee <- Map.lookup c byId, Just _ <- mdLifted callee -> clone scope callee
        MLetVal n v b -> walk d scope v >> walk d (Map.insert n (mRep v) scope) b
        MLam ps b -> walk d (bindAll ps scope) b
        MCase s branches ->
          do  walk d scope s
              forM_ branches (\(p, b) -> walk d (bindAll (patBinders p) scope) b)
        _ -> mapM_ (walk d scope) (children e)

    bindAll vs scope =
      Map.union (Map.fromList vs) scope

    found :: MDef -> String -> State W ()
    found d what =
      let CloneId k = mdClone d
          msg = "representation check: " ++ what ++ ", in " ++ mdName d ++ " (clone " ++ show k ++ ")"
      in modify' (\w -> if take 1 (_found w) == [msg] then w else w { _found = msg : _found w })
