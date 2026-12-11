{-# OPTIONS_GHC -Wall #-}
{-# LANGUAGE PatternGuards #-}
module Ficus.Mono.MtSched
  ( patchSched
  )
  where


-- T1c-2: the hooks of an MT program in runtime/fic_sched.h, after every other patch (Concurrent's step loop, IO-c's timer loop).
-- They tell the owner check of FIC_CHECK builds (runtime/fic_mt_owner.h) which domain runs: a process's step runs in the domain of the
-- process, a timer's work (a sleep's resume, the task of an interval) in the domain of the process that set it. In every other build
-- the macros are empty. ST programs, and MT programs without Concurrent's scheduler, keep the text unchanged.


import qualified Data.List as List


patchSched :: String -> Either String String
patchSched text =
  do  t1 <- replaceOnce
              "    fic_conc_cur_p = q;\n    fic_sched_step((fic_proc *)q);\n    fic_conc_cur_p = NULL;\n    FIC_RC_DROP(q);\n"
              "    fic_conc_cur_p = q;\n    FIC_MT_DOM_PUSH_OF(q);                                      /* T1c-2: the domain of the process (fic_mt_owner.h) */\n    fic_sched_step((fic_proc *)q);\n    fic_conc_cur_p = NULL;\n    FIC_RC_DROP(q);\n    FIC_MT_DOM_POP();\n"
              text
      t2 <- replaceOnce
              "    t = fic_tm_pop_at(0);\n"
              "    t = fic_tm_pop_at(0);\n    FIC_MT_DOM_PUSH_OF(t.proc);                                 /* T1c-2: the domain of the timer's process */\n"
              t1
      t3 <- replaceOnce
              "      FIC_RC_DROP(t.proc);\n    } else {"
              "      FIC_RC_DROP(t.proc);\n      FIC_MT_DOM_POP();\n    } else {"
              t2
      replaceOnce
        "      { fic_ref q = fic_sched_raw_spawn(task); FIC_RC_DROP(q); }\n"
        "      { fic_ref q = fic_sched_raw_spawn(task); FIC_RC_DROP(q); }\n      FIC_MT_DOM_POP();\n"
        t3


replaceOnce :: String -> String -> String -> Either String String
replaceOnce old new text =
  case breakOn text of
    Just (a, b) | Nothing <- breakOn b -> Right (a ++ new ++ b)
    _ -> Left ("internal: MtSched.patchSched: the scheduler text has not exactly one `" ++ takeWhile (/= '\n') (dropWhile (== ' ') old) ++ "`")
  where
    breakOn s = go "" s
      where
        go acc r
          | old `List.isPrefixOf` r = Just (reverse acc, drop (length old) r)
          | otherwise = case r of { [] -> Nothing; c : r' -> go (c : acc) r' }
