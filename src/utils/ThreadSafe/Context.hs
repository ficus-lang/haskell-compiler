-- T5-A5: what the two implementations of ThreadSafe.Fork (src/threaded, src/sequential) share: the context added to an
-- exception that leaves a forked action.
module ThreadSafe.Context
  ( Context(..)
  , ContextException(..)
  , recrashWith
  )
  where


import Control.Exception (Exception(..), SomeException)



class Context k where
  toContextChars :: k -> [Char]


data ContextException =
  ContextException SomeException String


instance Show ContextException where
  show (ContextException err ctx) =
    show err ++ " (" ++ ctx ++ ")"


instance Exception ContextException


-- the exception with the context of the key, unless it has one already (from a fork further in)
recrashWith :: (Context k) => k -> SomeException -> SomeException
recrashWith key x =
  case fromException x of
    Just (ContextException _ _) -> x
    Nothing                     -> toException $ ContextException x (toContextChars key)
