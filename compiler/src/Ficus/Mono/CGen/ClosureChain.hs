{-# OPTIONS_GHC -Wall #-}
module Ficus.Mono.CGen.ClosureChain
  ( chunkArity
  , chunks
  , chainLayouts
  , emitChain
  , chainedApply
  )
  where


-- CLOSURE-N: closures of more than `chunkArity` parameters (packages BOARD request 11).
--
-- The closure runtime (runtime/fic_closure.h) has entry functions of arity 1 to 9. Like Elm's JS (F2..F9, A2..A9),
-- a function of more parameters is curried in chunks of 9 when it is a value: the code of its closure has arity 9,
-- and its entry returns a closure (a "rest object") of the remaining arity that holds the original closure and the
-- arguments so far. The entry of the last rest object calls the full N-ary entry of the clone (Closures.closureSection:
-- self borrowed, arguments owned), so ownership and the clone call are as for any closure. A direct call of the clone
-- is not affected; a call of a function value with more than 9 arguments is split by Expr.closureCall (fic_ap9, then
-- fic_ap<k>_own on the result). No runtime code: partial application, over-application and the generic drop of
-- the rest objects (FIC_TAG_CLOSURE, references first) are those of every closure.
--
-- Rest object k (k >= 1) holds the original closure and the first 9k arguments, as the ABI class of the parameter
-- (a struct is boxed). Its entry copies the fields it needs (a count on each reference: the rest object is borrowed,
-- it may be shared) into rest object k+1, or into the arguments of the full entry.


import Control.Monad (forM, forM_, when)
import Control.Monad.State.Strict (gets)
import qualified Data.List as List
import Ficus.Mono.Class
import Ficus.Mono.Ir
import Ficus.Mono.Layout

import Ficus.Mono.CGen.Base (G(..), CG, emit, indented)
import Ficus.Mono.CGen.CText (abiClass, wordSel, wordMk)
import Ficus.Mono.CGen.Values (sitePre, sitePost)


chunkArity :: Int
chunkArity = 9


chunks :: [a] -> [[a]]
chunks [] = []
chunks xs = let (a, b) = splitAt chunkArity xs in a : chunks b


-- the fields of rest object k: the original closure, then the first 9k arguments
restLayout :: MDef -> Int -> [(String, Class, Class)]
restLayout d k =
  ("f", CRef, CRef) : [ ("a" ++ show i, ac, ac) | (i, (_, pc)) <- zip [0 :: Int ..] (take (chunkArity * k) (mdParams d)), let ac = abiClass pc ]


restCount :: MDef -> Int
restCount d = length (chunks (mdParams d)) - 1


chainLayouts :: [MDef] -> [[(String, Class, Class)]]
chainLayouts ds = [ restLayout d k | d <- ds, length (mdParams d) > chunkArity, k <- [1 .. restCount d] ]


-- emits the entries and code descriptors of the rest objects of `d`, and the entry of arity 9 of its closure code;
-- returns that entry's name. `full` is the N-ary entry, `base` the prefix of the new names, `tyName` the C type of a layout.
emitChain :: ([(String, Class, Class)] -> String) -> MDef -> String -> String -> CG String
emitChain tyName d full base =
  do  rcMode <- gets gRc
      let ps = mdParams d
          n = restCount d
          entryK k = base ++ "_c" ++ show k
          codeK k = base ++ "_k" ++ show k
          dupIf c v = when (rcMode && c == CRef) (emit ("fic_dup(" ++ v ++ ");"))
          arityOf k = length (chunks ps !! k)
          header k = emit ("static fic_word " ++ entryK k ++ "(fic_ref self" ++ concat [ ", fic_word b" ++ show i | i <- [0 .. arityOf k - 1] ] ++ ") {")
      -- the last rest object calls the full entry with the original closure (borrowed) and owned arguments
      header n
      indented $
        do  let l = restLayout d n
                t = tyName l
                fcs = [ fc | (_, _, fc) <- l ]
            emit (t ++ " *s = (" ++ t ++ " *)self;")
            ws <- forM (drop 1 (zip [0 :: Int ..] fcs)) $ \(i, fc) ->
                    do  let v = fieldRead classType fcs i "s"
                        dupIf fc v
                        return (wordMk fc v)
            let new = [ "b" ++ show i | i <- [0 .. arityOf n - 1] ]
            emit ("return " ++ full ++ "(" ++ List.intercalate ", " (fieldRead classType fcs 0 "s" : ws ++ new) ++ ");")
      emit "}"
      emit ("static const fic_code " ++ codeK n ++ " = { (void (*)(void))" ++ entryK n ++ ", " ++ show (arityOf n) ++ "u" ++ (if rcMode then ", 0" else "") ++ " };")
      -- rest objects n-1 .. 0 (0: the closure itself) build rest object k+1
      forM_ (reverse [0 .. n - 1]) $ \k ->
        do  header k
            indented $
              do  let lNext = restLayout d (k + 1)
                      tNext = tyName lNext
                      fNext = [ fc | (_, _, fc) <- lNext ]
                  -- the values of the old fields and the original closure (k = 0: self, borrowed: it takes a count)
                  old <-
                    if k == 0
                      then do { when rcMode (emit "fic_dup(self);"); return ["self"] }
                      else
                        do  let l = restLayout d k
                                t = tyName l
                                fcs = [ fc | (_, _, fc) <- l ]
                            emit (t ++ " *s = (" ++ t ++ " *)self;")
                            forM (zip [0 :: Int ..] fcs) $ \(i, fc) ->
                              do  let v = fieldRead classType fcs i "s"
                                  dupIf fc v
                                  return v
                  let new = [ "b" ++ show i ++ wordSel fc | (i, fc) <- zip [0 :: Int ..] (drop (length old) fNext) ]
                  ms <- sitePre ("closure rest " ++ mdName d)
                  emit (tNext ++ " *o = (" ++ tNext ++ " *)fic_alloc(sizeof(" ++ tNext ++ "), FIC_TAG_CLOSURE, " ++ show (nptrOf fNext) ++ ");")
                  sitePost ms "o"
                  emit ("o->code = &" ++ codeK (k + 1) ++ ";")
                  forM_ (zip [0 :: Int ..] (old ++ new)) $ \(i, v) -> mapM_ emit (fieldStores fNext i "o" v)
                  emit "return fic_w_p(&o->h);"
            emit "}"
            when (k > 0) $
              emit ("static const fic_code " ++ codeK k ++ " = { (void (*)(void))" ++ entryK k ++ ", " ++ show (arityOf k) ++ "u" ++ (if rcMode then ", 0" else "") ++ " };")
      return (entryK (0 :: Int))


-- a call of a function value with any number of arguments: fic_ap<k> per chunk of 9; every chunk after the first
-- consumes the closure the previous one returned (fic_ap<k>_own). `own`: the first call consumes the function value.
-- The arguments are (is a reference, word expression), atoms.
chainedApply :: Bool -> String -> [(Bool, String)] -> String
chainedApply own h args =
  case chunks args of
    [] -> h
    c : cs -> List.foldl' (\acc ch -> ap True (acc ++ ".p") ch) (ap own h c) cs
  where
    ap o f ch =
      let mask = sum [ 2 ^ i | (i, (True, _)) <- zip [0 :: Int ..] ch ] :: Int
      in "fic_ap" ++ show (length ch) ++ (if o then "_own(" else "(") ++ f ++ ", " ++ show mask ++ "u, " ++ List.intercalate ", " (map snd ch) ++ ")"
