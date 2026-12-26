{-# OPTIONS_GHC -Wall #-}
{-# LANGUAGE PatternGuards #-}
module Firmiana.Mono.CGen.Structs
  ( structsOf
  , allObjects
  , structDef
  , isConcType
  , isVectorType
  , isLazyType
  )
  where


-- Firmiana.Mono.CGen: types and struct layout: which structs and objects a program needs, and their definitions.


import qualified Data.Map.Strict as Map
import Firmiana.Mono.Overlay (vectorMarker, vectorTypeName)
import Firmiana.Mono.Concurrent (concOn, concTypeNames)
import Firmiana.Mono.Lazy (lazyOn, lazyTypeName)
import Firmiana.Mono.Class
import Firmiana.Mono.Distinct (distinctOn)
import Firmiana.Mono.Ir
import Firmiana.Mono.Layout

import Firmiana.Mono.CGen.Base (Info(..))
import Firmiana.Mono.CGen.CText (boxedClass)



-- struct types used by the program, inner ones first
structsOf :: [MDef] -> [[Class]]
structsOf clones =
  distinctOn id (concatMap fromClass (concatMap classesOfDef clones))
  where
    fromClass c =
      case c of
        CStruct fs -> concatMap fromClass fs ++ [fs]
        _ -> []


classesOfDef :: MDef -> [Class]
classesOfDef d =
  mdResult d : map snd (mdParams d) ++ maybe [] classesOfExpr (mdBody d)


classesOfExpr :: MExpr -> [Class]
classesOfExpr e =
  mRep e : concatMap classesOfExpr (children e) ++
  (case mNode e of
     MCase _ bs -> concatMap (classesOfPat . fst) bs
     _ -> [])


classesOfPat :: MPat -> [Class]
classesOfPat (MPat c n) =
  c : (case n of
         PCtor _ _ ps -> concatMap classesOfPat ps
         PTuple ps -> concatMap classesOfPat ps
         PCons a b -> classesOfPat a ++ classesOfPat b
         PAlias p _ -> classesOfPat p
         PRecord fs -> [ fc | (_, _, fc) <- fs ]
         _ -> [])


-- the object layouts of the program: those of constructors and list cells, and one box per struct class (a struct held
-- where a single word is needed: a closure word, an array element, a variable of unconstrained type); `structs`: structsOf the clones
allObjects :: [[Class]] -> [MDef] -> [[Class]]
allObjects structs clones = distinctOn id (objectsOf clones ++ [ [CStruct fs] | fs <- structs ])


-- the layouts of the heap objects of constructors and list cells: a header and the fields (STAGE3-PLAN: a
-- struct field of a constructor is boxed, so a field class is never a struct)
objectsOf :: [MDef] -> [[Class]]
objectsOf clones =
  distinctOn id (concatMap (\d -> maybe [] objectsOfExpr (mdBody d)) clones)


objectsOfExpr :: MExpr -> [[Class]]
objectsOfExpr e =
  concatMap objectsOfExpr (children e) ++
  (case mNode e of
     MCall (MExpr _ (MCtor _ _ (Key parts))) _ -> [[ c | ByClass c <- parts ]]
     MCall (MExpr _ (MKernel "elm/core:List.cons" (Key [ByClass c]))) _ -> [[c, CRef]]
     MList xs -> [] : [ [boxedClass (mRep x), CRef] | x <- take 1 xs ]
     MCtor _ _ (Key []) -> [[]]
     MCase _ bs -> concatMap (objectsOfPat . fst) bs
     _ -> [])


objectsOfPat :: MPat -> [[Class]]
objectsOfPat (MPat _ n) =
  case n of
    PCtor _ _ ps -> [ map (boxedClass . mpRep) ps | not (null ps) ] ++ concatMap objectsOfPat ps
    PTuple ps -> concatMap objectsOfPat ps
    PCons a b -> [boxedClass (mpRep a), CRef] : objectsOfPat a ++ objectsOfPat b
    PAlias p _ -> objectsOfPat p
    _ -> []


structDef :: [Class] -> [String]
structDef fs =
  [ "typedef struct { " ++ (if null fs then "char pad; " else concat [ classType c ++ " f" ++ show i ++ "; " | (i, c) <- zip [0 :: Int ..] fs ]) ++ "} " ++ classType (CStruct fs) ++ ";" ]


-- | T1a-2: a handle type of the Concurrent overlay (its markers are there; a module `Concurrent` of the project is ordinary code)
isConcType :: Info -> String -> Bool
isConcType info n =
  n `elem` concTypeNames && concOn (\u -> [ c | (c, _, _) <- usCtors u ]) (iUnions info)


-- | LAZY-1a: the cell type of the Lazy overlay (its marker is there; a module `Lazy` of the project is ordinary code)
isLazyType :: Info -> String -> Bool
isLazyType info n =
  n == lazyTypeName && lazyOn (\u -> [ c | (c, _, _) <- usCtors u ]) (iUnions info)


isVectorType :: Info -> String -> Bool
isVectorType info n =
  n == vectorTypeName && maybe False (\u -> [ c | (c, _, _) <- usCtors u ] == [vectorMarker]) (Map.lookup n (iUnions info))
