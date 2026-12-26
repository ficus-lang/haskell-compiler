{-# OPTIONS_GHC -Wall #-}
{-# LANGUAGE PatternGuards #-}
module Firmiana.Mono.CGen.Pattern
  ( compilePat
  )
  where


-- Firmiana.Mono.CGen: pattern matching.


import Control.Monad (forM)
import Firmiana.Mono.Class
import Firmiana.Mono.Ir
import Firmiana.Mono.Layout

import Firmiana.Mono.CGen.Base (CG, failWith)
import Firmiana.Mono.CGen.CText (boxedClass, literal)
import Firmiana.Mono.CGen.PatLoad (fieldLoad)
import Firmiana.Mono.CGen.Values (adaptPure)



-- the conditions a value must meet and the variables bound, for a pattern against the C expression `path`
-- that holds a value of class `raw`
compilePat :: String -> Class -> MPat -> CG ([String], [(String, Class, String)])
compilePat path raw (MPat cls node) =
  case node of
    PWild -> return ([], [])
    PVar n -> do { p <- view; return ([], [(n, cls, p)]) }
    PAlias q n ->
      do  p <- view
          (cs, bs) <- compilePat path raw q
          return (cs, (n, cls, p) : bs)
    PLit l ->
      case l of
        LString str -> do { lit <- literal CRef (LString str); return (["fmn_str_eq(" ++ path ++ ", " ++ lit ++ ")"], []) }
        _ -> do { lit <- literal cls l; return ([path ++ " == " ++ lit], []) }
    PTuple ps ->
      do  sp <- struct
          case sp of
            (path', CStruct fs) -> subs [ (path' ++ ".f" ++ show i, f, p) | (i, f, p) <- zip3 [0 :: Int ..] fs ps ]
            _ -> bad
    PRecord fs ->
      do  sp <- struct
          case sp of
            (path', CStruct fcs) ->
              do  bs <- forM fs $ \(i, n, c) ->
                    do  p <- adaptPure (fcs !! i) c (path' ++ ".f" ++ show i)
                        return (n, c, p)
                  return ([], bs)
            _ -> bad
    PCtor _ tag ps ->
      do  let test = if raw == CEnum then [path ++ " == " ++ show tag] else [tagTest tag]
          let fcs = map (boxedClass . mpRep) ps
          (cs, bs) <- subs [ (fieldLoad f p (fieldRead classType fcs i ("((" ++ objType fcs ++ " *)(" ++ path ++ "))")), f, p) | (i, f, p) <- zip3 [0 :: Int ..] fcs ps ]
          return (test ++ cs, bs)
    PNil -> return ([tagTest 0], [])
    PCons h t ->
      do  let fcs = [boxedClass (mpRep h), CRef]
          let cell = "((" ++ objType fcs ++ " *)(" ++ path ++ "))"
          (cs, bs) <- subs [ (fieldLoad (fcs !! 0) h (fieldRead classType fcs 0 cell), fcs !! 0, h), (fieldLoad CRef t (fieldRead classType fcs 1 cell), CRef, t) ]
          return (tagTest 1 : cs, bs)
  where
    tagTest :: Int -> String
    tagTest tag = "((fmn_hdr *)(" ++ path ++ "))->tag == " ++ show tag ++ "u"
    bad = failWith "internal: a pattern does not fit the class of its value" >> return ([], [])
    view = adaptPure raw cls path
    -- the struct a tuple or record pattern looks into: a boxed one is read out of its heap object first
    struct = case (raw, cls) of
      (CRef, CStruct _) -> do { p <- adaptPure raw cls path; return (p, cls) }
      _ -> return (path, raw)
    subs xs =
      do  rs <- forM xs (\(p, r, q) -> compilePat p r q)
          return (concatMap fst rs, concatMap snd rs)
