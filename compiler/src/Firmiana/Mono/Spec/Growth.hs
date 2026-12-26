{-# OPTIONS_GHC -Wall #-}
module Firmiana.Mono.Spec.Growth
  ( keyLimit
  , limitMessage
  , Growth
  , noGrowth
  , growthCurrent
  , setGrowthCurrent
  , keySize
  , Verdict(..)
  , admit
  )
  where


-- Firmiana.Mono.Spec: the bound that stops an unbounded specialization (SPEC-64, docs/notes/SPEC-64.md).
--
-- A definition may have any number of instances. Only those that GROW are counted: an instance whose chain of requesting
-- clones (the clone that first asked for it, the one that asked for that one, ...) holds the same definition at a smaller
-- key. At most `keyLimit` such instances of one definition are made.
--
-- This ends every specialization. The requests form a tree in which each clone has finitely many children, so an endless set
-- of clones has an endless chain. On it some definition occurs endlessly often, each time with another key, so the sizes of
-- its keys have no upper bound (there are finitely many keys up to a size), so endlessly many are larger than its first.
-- The count is per definition and not per chain: a recursion at two larger types (`f (Maybe a)` and `f (List a)`) would
-- otherwise make 2^64 instances before any one chain is long enough.


import qualified Data.Map.Strict as Map
import qualified Data.Set as Set

import Firmiana.Mono.Class
import Firmiana.Mono.Ir (CloneId)


keyLimit :: Int
keyLimit = 64


limitMessage :: String -> Key -> String
limitMessage did key =
  "cannot specialize `" ++ did ++ "`: more than " ++ show keyLimit ++ " instances of it are needed that each come from an instance "
  ++ "at a smaller type (the last key: " ++ shorten (keyText key) ++ "). It is called at types that keep growing: a polymorphic "
  ++ "recursion through a `comparable` or `==` variable (give the function a fixed type or hide the growth in a custom type)."
  where shorten t = if length t > 160 then take 160 t ++ " ..." else t


data Growth =
  Growth
    { gCurrent :: Maybe CloneId                      -- the clone whose body is being specialized
    , gChains :: Map.Map CloneId (Map.Map String Int)    -- for a clone: the smallest key size of each definition on its chain (itself included)
    , gGrown :: Map.Map String Int                   -- the instances of a definition that grew
    , gRefused :: Set.Set String                     -- the definitions already refused: one message each
    }


noGrowth :: Growth
noGrowth = Growth Nothing Map.empty Map.empty Set.empty


growthCurrent :: Growth -> Maybe CloneId
growthCurrent = gCurrent


setGrowthCurrent :: Maybe CloneId -> Growth -> Growth
setGrowthCurrent c g = g { gCurrent = c }


-- a key's size is counted up to this: a type that doubles at each step is a shared tree, counting all of it would never end
sizeCap :: Int
sizeCap = 4000


-- the number of parts of a clone's types: those of its key and of the variables of the clones around it (a local definition)
keySize :: [KeyPart] -> Int
keySize parts = sizeCap - foldl part sizeCap parts
  where
    -- the budget left
    step n = max 0 (n - 1)
    part n p =
      if n <= 0 then 0 else
      case p of
        ByClass c -> cls (step n) c
        ByType t -> ty (step n) t
        ByApp AStr -> step n
        ByApp (AList c) -> cls (step n) c
        ByLayout fs -> foldl cls (step n) (map snd fs)
    cls n c =
      if n <= 0 then 0 else
      case c of
        CStruct cs -> foldl cls (step n) cs
        _ -> step n
    ty n t =
      if n <= 0 then 0 else
      foldl ty (step n) $
        case t of
          TyCon _ as -> as
          TyFun a r -> [a, r]
          TyRecord fs -> map snd fs
          TyTuple xs -> xs
          TyUnit -> []


data Verdict
  = Admitted       -- specialize it
  | Refused        -- one instance too many, the first of its definition: report it
  | Dropped        -- one too many again: nothing to do


-- | a new instance of a definition with a key of this size, asked for by the current clone
admit :: CloneId -> String -> Int -> Growth -> (Verdict, Growth)
admit cid did size g
  | grown && count >= keyLimit =
      (if Set.member did (gRefused g) then Dropped else Refused, g { gRefused = Set.insert did (gRefused g) })
  | otherwise =
      ( Admitted
      , g { gChains = Map.insert cid (Map.insertWith min did size above) (gChains g)
          , gGrown = if grown then Map.insert did (count + 1) (gGrown g) else gGrown g
          }
      )
  where
    above = maybe Map.empty (\c -> Map.findWithDefault Map.empty c (gChains g)) (gCurrent g)
    -- at the cap two sizes cannot be told apart: the instance counts
    grown = maybe False (\least -> least < size || size >= sizeCap) (Map.lookup did above)
    count = Map.findWithDefault 0 did (gGrown g)
