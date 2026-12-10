{-# OPTIONS_GHC -Wall #-}
{-# LANGUAGE TemplateHaskell #-}
{-# LANGUAGE PatternGuards #-}
module Ficus.Mono.MtPatch
  ( mtOn
  , patchPrelude
  , patchVector
  )
  where


-- T1c-m (docs/T1C-REFRESH.md section 8): the MT variant of the counts, the drop and the pool, for measurement. With FICUS_MT=1 the
-- runtime text of fic_rt.h (in the prelude) and fic_vector.h gets every block named by a section of runtime/fic_mt.h wrapped as
-- `#ifndef FIC_MT / block / #else / section / #endif`, so the C compiler's -DFIC_MT chooses the variant. Without FICUS_MT=1 the text
-- is not touched (ST identity). runtime/mt_patch.py applies the same rule for the runtime tests.


import qualified Data.List as List
import System.Environment (lookupEnv)
import System.IO.Unsafe (unsafePerformIO)

import Ficus.Mono.Embed (embedFiles)


{-# NOINLINE mtOn #-}
mtOn :: Bool
mtOn = unsafePerformIO (fmap (== Just "1") (lookupEnv "FICUS_MT"))


mtText :: String
mtText =
  $(embedFiles [ "runtime/fic_mt.h" ])


data Section = Section { sFile :: String, sCount :: Int, sFirst :: String, sLast :: String, sBody :: [String] }


sections :: [Section]
sections = go (lines mtText)
  where
    go ls = case ls of
      l : first : lst : close : rest
        | "/*@mt " `List.isPrefixOf` l, close == "*/", [f, n] <- words (drop 6 l) ->
            let (body, after) = break (== "/*@end*/") rest
            in Section f (read n) first lst body : go (drop 1 after)
      _ : rest -> go rest
      [] -> []


patchFile :: String -> String -> Either String String
patchFile file text = fmap unlines (foldl step (Right (lines text)) [ s | s <- sections, sFile s == file ])
  where
    step acc s =
      do  ls <- acc
          case [ k | (k, l) <- zip [0 :: Int ..] ls, l == sFirst s ] of
            [k] | (blk, rest) <- splitAt (sCount s) (drop k ls), length blk == sCount s, last blk == sLast s ->
                    Right (take k ls ++ ["#ifndef FIC_MT"] ++ blk ++ ["#else"] ++ sBody s ++ ["#endif"] ++ rest)
                | otherwise -> Left ("internal: MtPatch: " ++ file ++ ": the block at `" ++ sFirst s ++ "` does not end with `" ++ sLast s ++ "`")
            ks -> Left ("internal: MtPatch: " ++ file ++ ": `" ++ sFirst s ++ "` occurs " ++ show (length ks) ++ " times")


-- the prelude (fic_rt.h first) and the vector runtime, patched when FICUS_MT=1
patchPrelude :: String -> String
patchPrelude t = if mtOn then either (\e -> "#error \"" ++ e ++ "\"\n") id (patchFile "fic_rt.h" t) else t


patchVector :: String -> String
patchVector t = if mtOn then either (\e -> "#error \"" ++ e ++ "\"\n") id (patchFile "fic_vector.h" t) else t
