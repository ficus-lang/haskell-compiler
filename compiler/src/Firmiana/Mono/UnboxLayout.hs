{-# OPTIONS_GHC -Wall #-}
{-# LANGUAGE PatternGuards #-}
module Firmiana.Mono.UnboxLayout
  ( Ctor(..)
  , Layout(..)
  , mkLayout
  , lRes
  , local
  , filler
  , tagName
  , splitLeaves
  , rebuild
  )
  where


-- Rule 2 (Firmiana.Mono.Unbox, docs/H16-RULE2-DESIGN.md): the flat struct ("slots") of a set of constructors, and the values made of its
-- leaves. Taken out of Firmiana.Mono.Unbox for CLO-RET 2 (Firmiana.Mono.UnboxClosure), which gives a type one layout.


import qualified Data.Map.Strict as Map
import Data.Maybe (fromMaybe)

import Firmiana.Mono.Class
import Firmiana.Mono.Ir
import Firmiana.Mono.Layout (leavesOf)


data Ctor = Ctor
  { cName :: String
  , cTag :: Int
  , cKey :: Key
  , cFields :: [Class]
  , cSlots :: [Int]                    -- the slot (index into lAll) of each leaf of the fields, in order
  }

data Layout = Layout
  { lAll :: [Class]                    -- the classes of the struct fields: slots by leaf class, the tag among the enum slots
  , lTag :: Int                        -- the index of the tag
  , lCtors :: Map.Map Int Ctor
  , lWords :: Int
  }


lRes :: Layout -> Class
lRes l = CStruct (lAll l)


classOrder :: [Class]
classOrder = [CRef, CI64, CF64, CU32, CEnum, CUnit]


sizeOf :: Class -> Int
sizeOf c = case c of { CRef -> 8; CI64 -> 8; CF64 -> 8; CU32 -> 4; _ -> 1 }


-- | the layout for a set of constructors: a slot per leaf class and occurrence, shared by the constructors
mkLayout :: [(String, Int, Maybe Key, [Class])] -> Either String Layout
mkLayout [] = Left "no constructor leaf in the family"
mkLayout ctors0 =
  do  ctors <- merge ctors0
      let leafCls (_, _, _, fs) = concatMap leavesOf fs
          count x ct = length (filter (== x) (leafCls ct))
          need x = maximum (0 : map (count x) ctors) + (if x == CEnum then 1 else 0)
          order = concat [ replicate (need x) x | x <- classOrder ]
          -- the first enum slot is the tag
          start x = length (concat [ replicate (need y) y | y <- takeWhile (/= x) classOrder ])
          tagIx = start CEnum
          slotOf x i = start x + (if x == CEnum then 1 else 0) + i
          boxedC c = case c of { CStruct _ -> CRef; _ -> c }
          mk ct@(n, t, mk', fs) =
            let ls = leafCls ct
                idx = [ slotOf x (length (filter (== x) (take j ls))) | (j, x) <- zip [0 :: Int ..] ls ]
            in (t, Ctor n t (fromMaybe (Key (map (ByClass . boxedC) fs)) mk') fs idx)
          bytes = foldl (\off c -> let a = sizeOf c in ((off + a - 1) `div` a) * a + a) 0 order
          words' = (bytes + 7) `div` 8
      if words' > 8 then Left ("slot words " ++ show words') else Right (Layout order tagIx (Map.fromList (map mk ctors)) words')
  where
    merge xs = go [] xs
    go acc [] = Right (reverse acc)
    go acc (c@(n, t, k, fs) : rest) =
      case [ o | o@(_, t', _, _) <- acc, t' == t ] of
        [] -> go (c : acc) rest
        (n', _, k', fs') : _ | n' == n, fs' == fs, k' == k || k == Nothing || k' == Nothing ->
                                 go (if k' == Nothing && k /= Nothing then [ if t'' == t then c else o | o@(_, t'', _, _) <- acc ] else acc) rest
                             | otherwise -> Left ("constructor conflict at tag " ++ show t ++ " (" ++ n ++ " " ++ show fs ++ " against " ++ n' ++ " " ++ show fs' ++ ")")


-- | the constructor's name in the pattern that tests the tag of slots: also its name and its fields' classes in the source, which tell
-- Firmiana.Mono.UnboxClosureCheck whose slots the alternative takes (the generator reads the number only)
tagName :: Ctor -> String
tagName ct = "#tag " ++ cName ct ++ " " ++ show (cFields ct)


local :: Class -> String -> MExpr
local c n = MExpr c (MLocal n)


filler :: Class -> MExpr
filler c =
  case c of
    CRef -> MExpr CRef (MCtor "#filler" 0 (Key []))
    CF64 -> MExpr c (MLit (LFloat 0))
    CU32 -> MExpr c (MLit (LChar 0))
    CUnit -> MExpr c (MLit LUnit)
    _ -> MExpr c (MLit (LInt 0))


-- | cut a flat list of leaf expressions into the leaves of each field
splitLeaves :: [Class] -> [MExpr] -> [[MExpr]]
splitLeaves [] _ = []
splitLeaves (f : fs) xs = let n = length (leavesOf f) in take n xs : splitLeaves fs (drop n xs)


-- | rebuild a value of class `c` from its leaves (a struct from nested tuples)
rebuild :: Class -> [MExpr] -> MExpr
rebuild c leaves = fst (go c leaves)
  where
    go cls xs =
      case cls of
        CStruct fs ->
          let (parts, rest) = foldl (\(acc, ys) f -> let (p, ys') = go f ys in (acc ++ [p], ys')) ([], xs) fs
          in (MExpr cls (MTuple parts), rest)
        _ -> case xs of { x : rest -> (x, rest); [] -> (filler cls, []) }
