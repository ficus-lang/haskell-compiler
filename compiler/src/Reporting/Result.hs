module Reporting.Result
  ( Result(..)
  , RState(..)
  , RType(..)
  , run
  , ok
  , warn
  , throw
  , throws
  , mapError
  )
  where


import qualified Data.OneOrMore as OneOrMore
import qualified Reporting.Warning as Warning



-- RESULT


-- T5-A1: a first order step type (rank 1, so it can be translated to Firmiana).
-- The fields are lazy, as the info and warnings passed to continuations were.


newtype Result info warnings error a =
  Result (RState info warnings -> RType info warnings error a)


data RState info warnings =
  RState info warnings


data RType info warnings error a
  = Good a (RState info warnings)
  | Bad info warnings (OneOrMore.OneOrMore error)


run :: Result () [w] e a -> ([w], Either (OneOrMore.OneOrMore e) a)
run (Result k) =
  case k (RState () []) of
    Bad () w e -> (reverse w, Left e)
    Good a (RState () w) -> (reverse w, Right a)



-- HELPERS


ok :: a -> Result i w e a
ok a =
  Result $ \state ->
    Good a state


warn :: Warning.Warning -> Result i [Warning.Warning] e ()
warn warning =
  Result $ \(RState i warnings) ->
    Good () (RState i (warning:warnings))


throw :: e -> Result i w e a
throw e =
  Result $ \(RState i w) ->
    Bad i w (OneOrMore.one e)


throws :: OneOrMore.OneOrMore e -> Result i w e a
throws xs =
  Result $ \(RState i w) ->
    Bad i w xs


mapError :: (e -> e') -> Result i w e a -> Result i w e' a
mapError func (Result k) =
  Result $ \state ->
    case k state of
      Good a state1 -> Good a state1
      Bad i w e -> Bad i w (OneOrMore.map func e)



-- FANCY INSTANCE STUFF


instance Functor (Result i w e) where
  fmap func (Result k) =
    Result $ \state ->
      case k state of
        Good a state1 -> Good (func a) state1
        Bad i w e -> Bad i w e
  {-# INLINE fmap #-}


instance Applicative (Result i w e) where
  pure = ok
  {-# INLINE pure #-}

  -- the second action runs even when the first fails: the errors accumulate
  (<*>) (Result kf) (Result kv) =
    Result $ \state ->
      case kf state of
        Bad i1 w1 e1 ->
          case kv (RState i1 w1) of
            Bad i2 w2 e2 -> Bad i2 w2 (OneOrMore.more e1 e2)
            Good _ (RState i2 w2) -> Bad i2 w2 e1

        Good func state1 ->
          case kv state1 of
            Bad i2 w2 e2 -> Bad i2 w2 e2
            Good value state2 -> Good (func value) state2
  {-# INLINE (<*>) #-}

  (*>) (Result ka) (Result kb) =
    Result $ \state ->
      case ka state of
        Bad i w e -> Bad i w e
        Good _ state1 -> kb state1
  {-# INLINE (*>) #-}


instance Monad (Result i w e) where
  (>>=) (Result ka) callback =
    Result $ \state ->
      case ka state of
        Bad i w e -> Bad i w e
        Good a state1 ->
          case callback a of
            Result kb -> kb state1
  {-# INLINE (>>=) #-}

