{-# OPTIONS_GHC -funbox-strict-fields #-}
{-# LANGUAGE BangPatterns, GeneralizedNewtypeDeriving #-}
-- Firmiana (T5-A4): the store of the type checker over IO (see Type.Store, which chooses it).  The union find is Elm's
-- Type.UnionFind, unchanged.
module Type.Store.Mutable
  ( M
  , run
  , loop
  , Point, fresh, get, set, modify, union, equivalent, redundant
  , Pools, newPools, poolCount, readPool, writePool, modifyPool, growPools, freezePools
  , Flag, newFlag, raise, isRaised
  , Counter, newCounter, nextCount
  , Recording, newRecording, recordNode, recordDef, recordedNodes, recordedDefs
  )
  where


{- The union find is based on the following implementations:

  - https://hackage.haskell.org/package/union-find-0.2/docs/src/Data-UnionFind-IO.html
  - http://yann.regis-gianas.org/public/mini/code_UnionFind.html

It seems like the OCaml one came first, but I am not sure.

Compared to the Haskell implementation, the major changes here include:

  1. No more reallocating PointInfo when changing the weight
  2. Using the strict modifyIORef

-}


import Control.Monad ( when )
import Data.IORef (IORef, modifyIORef', newIORef, readIORef, writeIORef)
import qualified Data.Map.Strict as Map
import qualified Data.Vector as Vector
import qualified Data.Vector.Mutable as MVector
import Data.Word (Word32)
import System.IO.Unsafe (unsafePerformIO)

import Type.Recorder.Key (Key, DefKey)



-- THE MONAD


newtype M d a =
  M (IO a)
  deriving (Functor, Applicative, Monad)


run :: M d a -> a
run (M io) =
  unsafePerformIO io


-- | Firmiana (STACK-1): `step` again and again from `start`, until it gives Right.  In Firmiana this is a loop
-- (kernel/Compiler/Type/Store/Persistent.fmn): a recursion through `>>=` keeps a C frame for each round there.
loop :: (s -> M d (Either s a)) -> s -> M d a
loop step start =
  do  r <- step start
      case r of
        Left next -> loop step next
        Right answer -> return answer



-- POINTS


newtype Point a =
  Pt (IORef (PointInfo a))
  deriving Eq


data PointInfo a
  = Info {-# UNPACK #-} !(IORef Word32) {-# UNPACK #-} !(IORef a)
  | Link {-# UNPACK #-} !(Point a)



-- UNION FIND


freshIO :: a -> IO (Point a)
freshIO value =
  do  weight <- newIORef 1
      desc <- newIORef value
      link <- newIORef (Info weight desc)
      return (Pt link)


reprIO :: Point a -> IO (Point a)
reprIO point@(Pt ref) =
  do  pInfo <- readIORef ref
      case pInfo of
        Info _ _ ->
          return point

        Link point1@(Pt ref1) ->
          do  point2 <- reprIO point1
              when (point2 /= point1) $
                do  pInfo1 <- readIORef ref1
                    writeIORef ref pInfo1
              return point2


getIO :: Point a -> IO a
getIO point@(Pt ref) =
  do  pInfo <- readIORef ref
      case pInfo of
        Info _ descRef ->
          readIORef descRef

        Link (Pt ref1) ->
          do  link' <- readIORef ref1
              case link' of
                Info _ descRef ->
                  readIORef descRef

                Link _ ->
                  getIO =<< reprIO point


setIO :: Point a -> a -> IO ()
setIO point@(Pt ref) newDesc =
  do  pInfo <- readIORef ref
      case pInfo of
        Info _ descRef ->
          writeIORef descRef newDesc

        Link (Pt ref1) ->
          do  link' <- readIORef ref1
              case link' of
                Info _ descRef ->
                  writeIORef descRef newDesc

                Link _ ->
                  do  newPoint <- reprIO point
                      setIO newPoint newDesc


modifyIO :: Point a -> (a -> a) -> IO ()
modifyIO point@(Pt ref) func =
  do  pInfo <- readIORef ref
      case pInfo of
        Info _ descRef ->
          modifyIORef' descRef func

        Link (Pt ref1) ->
          do  link' <- readIORef ref1
              case link' of
                Info _ descRef ->
                  modifyIORef' descRef func

                Link _ ->
                  do  newPoint <- reprIO point
                      modifyIO newPoint func


unionIO :: Point a -> Point a -> a -> IO ()
unionIO p1 p2 newDesc =
  do  point1@(Pt ref1) <- reprIO p1
      point2@(Pt ref2) <- reprIO p2

      Info w1 d1 <- readIORef ref1
      Info w2 d2 <- readIORef ref2

      if point1 == point2
        then writeIORef d1 newDesc
        else do
          weight1 <- readIORef w1
          weight2 <- readIORef w2

          let !newWeight = weight1 + weight2

          if weight1 >= weight2
            then
              do  writeIORef ref2 (Link point1)
                  writeIORef w1 newWeight
                  writeIORef d1 newDesc
            else
              do  writeIORef ref1 (Link point2)
                  writeIORef w2 newWeight
                  writeIORef d2 newDesc


equivalentIO :: Point a -> Point a -> IO Bool
equivalentIO p1 p2 =
  do  v1 <- reprIO p1
      v2 <- reprIO p2
      return (v1 == v2)


redundantIO :: Point a -> IO Bool
redundantIO (Pt ref) =
  do  pInfo <- readIORef ref
      case pInfo of
        Info _ _ ->
          return False

        Link _ ->
          return True


fresh :: d -> M d (Point d)
fresh value =
  M (freshIO value)


get :: Point d -> M d d
get point =
  M (getIO point)


set :: Point d -> d -> M d ()
set point desc =
  M (setIO point desc)


modify :: Point d -> (d -> d) -> M d ()
modify point func =
  M (modifyIO point func)


union :: Point d -> Point d -> d -> M d ()
union p1 p2 desc =
  M (unionIO p1 p2 desc)


equivalent :: Point d -> Point d -> M d Bool
equivalent p1 p2 =
  M (equivalentIO p1 p2)


redundant :: Point d -> M d Bool
redundant point =
  M (redundantIO point)



-- POOLS


-- Firmiana (POOLS): the vector is behind a reference, so that growing it is seen by every holder of the pools
newtype Pools d =
  Pools (IORef (MVector.IOVector [Point d]))


newPools :: Int -> M d (Pools d)
newPools size =
  M $
  do  vector <- MVector.replicate size []
      Pools <$> newIORef vector


poolCount :: Pools d -> M d Int
poolCount (Pools ref) =
  M (MVector.length <$> readIORef ref)


readPool :: Pools d -> Int -> M d [Point d]
readPool (Pools ref) rank =
  M $
  do  vector <- readIORef ref
      MVector.read vector rank


writePool :: Pools d -> Int -> [Point d] -> M d ()
writePool (Pools ref) rank points =
  M $
  do  vector <- readIORef ref
      MVector.write vector rank points


modifyPool :: Pools d -> Int -> ([Point d] -> [Point d]) -> M d ()
modifyPool (Pools ref) rank func =
  M $
  do  vector <- readIORef ref
      MVector.modify vector func rank


growPools :: Pools d -> Int -> M d ()
growPools (Pools ref) more =
  M $
  do  vector <- readIORef ref
      let size = MVector.length vector
      longer <- MVector.grow vector more
      MVector.set (MVector.slice size more longer) []
      writeIORef ref longer


freezePools :: Pools d -> M d (Vector.Vector [Point d])
freezePools (Pools ref) =
  M (Vector.unsafeFreeze =<< readIORef ref)



-- FLAGS


newtype Flag =
  Flag (IORef Bool)


newFlag :: M d Flag
newFlag =
  M (Flag <$> newIORef False)


raise :: Flag -> M d ()
raise (Flag ref) =
  M (writeIORef ref True)


isRaised :: Flag -> M d Bool
isRaised (Flag ref) =
  M (readIORef ref)



-- COUNTERS


newtype Counter =
  Counter (IORef Int)


newCounter :: M d Counter
newCounter =
  M (Counter <$> newIORef 0)


nextCount :: Counter -> M d Int
nextCount (Counter ref) =
  M $
  do  n <- readIORef ref
      writeIORef ref $! n + 1
      return n



-- RECORDINGS


data Recording d =
  Recording (IORef (Map.Map Key (Point d))) (IORef (Map.Map DefKey (Point d)))


newRecording :: M d (Recording d)
newRecording =
  M (Recording <$> newIORef Map.empty <*> newIORef Map.empty)


recordNode :: Recording d -> Key -> Point d -> M d Bool
recordNode (Recording ref _) key point =
  M (insertNew ref key point)


recordDef :: Recording d -> DefKey -> Point d -> M d Bool
recordDef (Recording _ ref) key point =
  M (insertNew ref key point)


insertNew :: (Ord k) => IORef (Map.Map k v) -> k -> v -> IO Bool
insertNew ref key value =
  do  table <- readIORef ref
      if Map.member key table
        then return False
        else
          do  writeIORef ref (Map.insert key value table)
              return True


recordedNodes :: Recording d -> M d (Map.Map Key (Point d))
recordedNodes (Recording ref _) =
  M (readIORef ref)


recordedDefs :: Recording d -> M d (Map.Map DefKey (Point d))
recordedDefs (Recording _ ref) =
  M (readIORef ref)
