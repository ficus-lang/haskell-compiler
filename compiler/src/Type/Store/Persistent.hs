{-# LANGUAGE BangPatterns, UnboxedTuples #-}
-- Firmiana (T5-A4): the store of the type checker as a persistent value threaded through a state monad (see Type.Store,
-- which chooses it): every reference is an Int, the cells are in one IntMap per type of cell.  No IO, no exceptions, no
-- coercions.
--
-- One thing must stay as in Type.Store.Mutable, because the solver can observe it: which of two points a union makes the
-- link (`redundant` asks; the weights decide).
--
-- Nothing is freed before the run ends, except frozen pools.
module Type.Store.Persistent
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


import qualified Data.IntMap.Strict as IntMap
import qualified Data.IntSet as IntSet
import qualified Data.Map.Strict as Map
import qualified Data.Vector as Vector

import Type.Recorder.Key (Key, DefKey)



-- THE STORE


data Store d =
  Store
    { _next :: !Int                                  -- the next unused reference, of any type
    , _points :: !(IntMap.IntMap (Node d))
    , _pools :: !(IntMap.IntMap (Ranks d))
    , _raised :: !IntSet.IntSet                      -- the raised flags
    , _counters :: !(IntMap.IntMap Int)
    , _nodes :: !(IntMap.IntMap (Map.Map Key (Point d)))
    , _defs :: !(IntMap.IntMap (Map.Map DefKey (Point d)))
    }


data Node d
  = Root !Int d       -- weight, value
  | Link !Int


data Ranks d =
  Ranks !Int !(IntMap.IntMap [Point d])     -- how many ranks, and the pools that are not empty


empty :: Store d
empty =
  Store 0 IntMap.empty IntMap.empty IntSet.empty IntMap.empty IntMap.empty IntMap.empty



-- THE MONAD


newtype M d a =
  M (Store d -> (# a, Store d #))


run :: M d a -> a
run (M step) =
  case step empty of
    (# value, _ #) -> value


instance Functor (M d) where
  {-# INLINE fmap #-}
  fmap func (M step) =
    M $ \s0 ->
      case step s0 of
        (# value, s1 #) -> (# func value, s1 #)


instance Applicative (M d) where
  {-# INLINE pure #-}
  pure value =
    M $ \s -> (# value, s #)

  {-# INLINE (<*>) #-}
  (<*>) (M stepFunc) (M stepArg) =
    M $ \s0 ->
      case stepFunc s0 of
        (# func, s1 #) ->
          case stepArg s1 of
            (# arg, s2 #) -> (# func arg, s2 #)


instance Monad (M d) where
  {-# INLINE (>>=) #-}
  (>>=) (M step) callback =
    M $ \s0 ->
      case step s0 of
        (# value, s1 #) ->
          case callback value of
            M next -> next s1


-- | Firmiana (STACK-1): `step` again and again from `start`, until it gives Right.  In Firmiana this is a loop
-- (kernel/Compiler/Type/Store/Persistent.fmn): a recursion through `>>=` keeps a C frame for each round there.
loop :: (s -> M d (Either s a)) -> s -> M d a
loop step start =
  M $ \s0 -> go start s0
  where
    go x s0 =
      case step x of
        M first ->
          case first s0 of
            (# Left next, s1 #) -> go next s1
            (# Right answer, s1 #) -> (# answer, s1 #)


-- read the store
{-# INLINE query #-}
query :: (Store d -> a) -> M d a
query func =
  M $ \s -> let !value = func s in (# value, s #)


-- change the store
{-# INLINE update #-}
update :: (Store d -> Store d) -> M d ()
update func =
  M $ \s0 -> let !s1 = func s0 in (# (), s1 #)


-- make a reference
{-# INLINE allocate #-}
allocate :: (Int -> Store d -> Store d) -> M d Int
allocate func =
  M $ \s0 ->
    let
      !ref = _next s0
      !s1 = func ref s0 { _next = ref + 1 }
    in
    (# ref, s1 #)


-- a reference of another run, or frozen pools
missing :: String -> a
missing kind =
  error ("Type.Store.Persistent: unknown reference (" ++ kind ++ ")")


find :: String -> Int -> IntMap.IntMap a -> a
find kind ref table =
  case IntMap.lookup ref table of
    Just value -> value
    Nothing -> missing kind



-- POINTS


newtype Point d =
  Pt Int
  deriving Eq


fresh :: d -> M d (Point d)
fresh value =
  Pt <$> allocate (\ref s -> s { _points = IntMap.insert ref (Root 1 value) (_points s) })


-- the root of a point: its reference, weight and value
data Found d =
  Found !Int !Int d


-- every point on the way is linked to the root
locate :: Point d -> M d (Found d)
locate (Pt start) =
  M $ \s ->
    let
      points = _points s
    in
    case find "point" start points of
      Root weight value ->
        (# Found start weight value, s #)

      Link first ->
        let
          climb passed ref =
            case find "point" ref points of
              Root weight value -> (# passed, Found ref weight value #)
              Link next -> climb (ref : passed) next
        in
        case climb [] first of
          (# [], found #) ->
            (# found, s #)

          -- the last point on the way is linked to the root already
          (# _ : passed, found@(Found root _ _) #) ->
            let
              relink table ref = IntMap.insert ref (Link root) table
              !points1 = foldl relink points (start : passed)
            in
            (# found, s { _points = points1 } #)


writeRoot :: Int -> Int -> d -> M d ()
writeRoot ref weight value =
  update (\s -> s { _points = IntMap.insert ref (Root weight value) (_points s) })


get :: Point d -> M d d
get point =
  do  Found _ _ value <- locate point
      return value


set :: Point d -> d -> M d ()
set point value =
  do  Found ref weight _ <- locate point
      writeRoot ref weight value


modify :: Point d -> (d -> d) -> M d ()
modify point func =
  do  Found ref weight value <- locate point
      let !newValue = func value
      writeRoot ref weight newValue


union :: Point d -> Point d -> d -> M d ()
union p1 p2 value =
  do  Found ref1 weight1 _ <- locate p1
      Found ref2 weight2 _ <- locate p2
      if ref1 == ref2
        then writeRoot ref1 weight1 value
        else
          if weight1 >= weight2
            then link ref2 ref1 (weight1 + weight2)
            else link ref1 ref2 (weight1 + weight2)
  where
    link from to weight =
      update (\s -> s { _points = IntMap.insert from (Link to) (IntMap.insert to (Root weight value) (_points s)) })


equivalent :: Point d -> Point d -> M d Bool
equivalent p1 p2 =
  do  Found ref1 _ _ <- locate p1
      Found ref2 _ _ <- locate p2
      return (ref1 == ref2)


redundant :: Point d -> M d Bool
redundant (Pt ref) =
  query $ \s ->
    case find "point" ref (_points s) of
      Root _ _ -> False
      Link _ -> True



-- POOLS


newtype Pools d =
  Pools Int


newPools :: Int -> M d (Pools d)
newPools size =
  Pools <$> allocate (\ref s -> s { _pools = IntMap.insert ref (Ranks size IntMap.empty) (_pools s) })


ranksOf :: Pools d -> Store d -> Ranks d
ranksOf (Pools ref) s =
  find "pools" ref (_pools s)


poolCount :: Pools d -> M d Int
poolCount pools =
  query $ \s ->
    case ranksOf pools s of
      Ranks size _ -> size


readPool :: Pools d -> Int -> M d [Point d]
readPool pools rank =
  query $ \s ->
    case ranksOf pools s of
      Ranks size table -> inside rank size (IntMap.findWithDefault [] rank table)


writePool :: Pools d -> Int -> [Point d] -> M d ()
writePool pools rank points =
  modifyPool pools rank (const points)


modifyPool :: Pools d -> Int -> ([Point d] -> [Point d]) -> M d ()
modifyPool pools@(Pools ref) rank func =
  update $ \s ->
    case ranksOf pools s of
      Ranks size table ->
        let
          points = func (IntMap.findWithDefault [] rank table)
          ranks = inside rank size (Ranks size (IntMap.insert rank points table))
        in
        s { _pools = IntMap.insert ref ranks (_pools s) }


inside :: Int -> Int -> a -> a
inside rank size value =
  if 0 <= rank && rank < size then value else missing ("rank " ++ show rank ++ " of " ++ show size)


growPools :: Pools d -> Int -> M d ()
growPools pools@(Pools ref) more =
  update $ \s ->
    case ranksOf pools s of
      Ranks size table ->
        s { _pools = IntMap.insert ref (Ranks (size + more) table) (_pools s) }


freezePools :: Pools d -> M d (Vector.Vector [Point d])
freezePools pools@(Pools ref) =
  do  Ranks size table <- query (ranksOf pools)
      update (\s -> s { _pools = IntMap.delete ref (_pools s) })
      return (Vector.generate size (\rank -> IntMap.findWithDefault [] rank table))



-- FLAGS


newtype Flag =
  Flag Int


newFlag :: M d Flag
newFlag =
  Flag <$> allocate (\_ s -> s)


raise :: Flag -> M d ()
raise (Flag ref) =
  update (\s -> s { _raised = IntSet.insert ref (_raised s) })


isRaised :: Flag -> M d Bool
isRaised (Flag ref) =
  query (\s -> IntSet.member ref (_raised s))



-- COUNTERS


newtype Counter =
  Counter Int


newCounter :: M d Counter
newCounter =
  Counter <$> allocate (\ref s -> s { _counters = IntMap.insert ref 0 (_counters s) })


nextCount :: Counter -> M d Int
nextCount (Counter ref) =
  do  n <- query (\s -> find "counter" ref (_counters s))
      update (\s -> s { _counters = IntMap.insert ref (n + 1) (_counters s) })
      return n



-- RECORDINGS


newtype Recording d =
  Recording Int


newRecording :: M d (Recording d)
newRecording =
  Recording <$> allocate (\ref s -> s { _nodes = IntMap.insert ref Map.empty (_nodes s), _defs = IntMap.insert ref Map.empty (_defs s) })


recordNode :: Recording d -> Key -> Point d -> M d Bool
recordNode recording@(Recording ref) key point =
  do  table <- recordedNodes recording
      if Map.member key table
        then return False
        else
          do  update (\s -> s { _nodes = IntMap.insert ref (Map.insert key point table) (_nodes s) })
              return True


recordDef :: Recording d -> DefKey -> Point d -> M d Bool
recordDef recording@(Recording ref) key point =
  do  table <- recordedDefs recording
      if Map.member key table
        then return False
        else
          do  update (\s -> s { _defs = IntMap.insert ref (Map.insert key point table) (_defs s) })
              return True


recordedNodes :: Recording d -> M d (Map.Map Key (Point d))
recordedNodes (Recording ref) =
  query (\s -> find "recording" ref (_nodes s))


recordedDefs :: Recording d -> M d (Map.Map DefKey (Point d))
recordedDefs (Recording ref) =
  query (\s -> find "recording" ref (_defs s))
