module Reporting.Task
  ( Task
  , run
  , throw
  , mapError
  --
  , io
  , mio
  , eio
  )
  where



-- TASKS


-- T5-A1r: first order (rank 1, so it can be translated to Firmiana).


newtype Task x a =
  Task (IO (Either x a))


run :: Task x a -> IO (Either x a)
run (Task task) =
  task


throw :: x -> Task x a
throw x =
  Task (return (Left x))


mapError :: (x -> y) -> Task x a -> Task y a
mapError func (Task task) =
  Task $
    do  result <- task
        case result of
          Right a -> return (Right a)
          Left x -> return (Left (func x))



-- IO


{-# INLINE io #-}
io :: IO a -> Task x a
io work =
  Task (Right <$> work)


mio :: x -> IO (Maybe a) -> Task x a
mio x work =
  Task $
    do  result <- work
        case result of
          Just a -> return (Right a)
          Nothing -> return (Left x)


eio :: (x -> y) -> IO (Either x a) -> Task y a
eio func work =
  Task $
    do  result <- work
        case result of
          Right a -> return (Right a)
          Left x -> return (Left (func x))



-- INSTANCES


instance Functor (Task x) where
  {-# INLINE fmap #-}
  fmap func (Task taskA) =
    Task $
      do  result <- taskA
          case result of
            Right a -> return (Right (func a))
            Left x -> return (Left x)


instance Applicative (Task x) where
  {-# INLINE pure #-}
  pure a =
    Task (return (Right a))

  {-# INLINE (<*>) #-}
  (<*>) (Task taskFunc) (Task taskArg) =
    Task $
      do  resultFunc <- taskFunc
          case resultFunc of
            Left x -> return (Left x)
            Right func ->
              do  resultArg <- taskArg
                  case resultArg of
                    Left x -> return (Left x)
                    Right arg -> return (Right (func arg))


instance Monad (Task x) where
  {-# INLINE return #-}
  return = pure

  {-# INLINE (>>=) #-}
  (>>=) (Task taskA) callback =
    Task $
      do  result <- taskA
          case result of
            Left x -> return (Left x)
            Right a ->
              case callback a of
                Task taskB -> taskB
