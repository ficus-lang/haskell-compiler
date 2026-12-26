{-# OPTIONS_GHC -Wall #-}
-- | Firmiana (JS-d2, docs/JS-FEATURES-DESIGN.md section 8, risk 1): a trace of how the member of a hidden parameter is chosen.
--
-- The C specializer (`Firmiana.Mono.Spec.memberRef`) and the JavaScript elaboration (`Firmiana.JsElab.memberAt`) each choose the
-- function that stands for `a has m` at a type.  When the environment variable FMN_RESOLVE_TRACE names a file, both append
-- one line per choice to it:
--
--     side <TAB> member <TAB> type head <TAB> choice
--
-- side `c` or `js`; the head is the type id (`author/project:Main.Money`, `elm/core:Basics.Int`) or `(tuple)`, `(record)`,
-- `(unit)`, `(fun)`; the choice is `member` (the type's own member, written or of the sized overlay) or `builtin` (elm/core's
-- definition, structural `eq` included).  `firmiana-tests/jsc/resolve_check.py` builds each program to both outputs and
-- requires every JavaScript choice to be the one C made at the same member and head.  Without the variable nothing is written.
module Firmiana.ResolveTrace
  ( enabled
  , emit
  )
  where


import qualified Control.Exception as E
import System.Environment (lookupEnv)
import System.IO.Unsafe (unsafePerformIO)


traceFile :: Maybe FilePath
traceFile =
  unsafePerformIO (lookupEnv "FMN_RESOLVE_TRACE")
{-# NOINLINE traceFile #-}


enabled :: Bool
enabled =
  traceFile /= Nothing


-- | the value, after the lines are appended (when the trace is on). T5-src2: by hand in the port (firmiana-tools/t5/kernel), where a
-- value that nothing uses is not computed
emit :: [String] -> a -> a
emit lines_ value =
  case traceFile of
    Nothing -> value
    Just path ->
      if null lines_ then value else
      unsafePerformIO (E.catch (appendFile path (unlines lines_)) (\e -> const (return ()) (e :: E.IOException)) >> return value)
{-# NOINLINE emit #-}
