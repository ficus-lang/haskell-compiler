-- T5-A5: what the two implementations of ThreadSafe.Fork (src/threaded, src/sequential) share: the context added to an
-- exception that leaves a forked action. T5-src2: also what Reporting asks about an exception of any type. The port has one type
-- for the failures of an action, not GHC's classes, so this module is written by hand there (firmiana-tools/t5/kernel).
module ThreadSafe.Context
  ( recrashWith
  , isInterrupt
  , isExit
  )
  where


import Control.Exception (AsyncException(UserInterrupt), Exception(..), SomeException)
import System.Exit (ExitCode)



data ContextException =
  ContextException SomeException String


instance Show ContextException where
  show (ContextException err ctx) =
    show err ++ " (" ++ ctx ++ ")"


instance Exception ContextException


-- the exception with the context of the key, unless it has one already (from a fork further in)
recrashWith :: [Char] -> SomeException -> SomeException
recrashWith context x =
  case fromException x of
    Just (ContextException _ _) -> x
    Nothing                     -> toException $ ContextException x context


-- Ctrl-C
isInterrupt :: SomeException -> Bool
isInterrupt x =
  case fromException x of
    Just UserInterrupt -> True
    _                  -> False


-- an exit that was asked for
isExit :: SomeException -> Bool
isExit x =
  case fromException x :: Maybe ExitCode of
    Just _  -> True
    Nothing -> False
