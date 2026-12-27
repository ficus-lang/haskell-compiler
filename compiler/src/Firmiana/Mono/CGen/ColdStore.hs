{-# OPTIONS_GHC -Wall #-}
-- | H22-8: the slow path of a checked Vector update of a NARROW element (a sized type at its natural width, G30: Word8, Int8, Word16,
-- Int16, Word32, Int32, Float32) takes the address of its own copy of the value, not of the value the fast path stores.
--
-- The update is `if (<unique and in range>) data[i] = vx; else v = fmn_vector_set(i, &vx, v, ...);`. Because `&vx` is taken, GCC keeps
-- vx in a stack slot and writes it there on every update, also when the fast path is taken; in a hot loop of byte or 16 bit stores
-- (the culling of the prime programs on Vector.fromWord64s's byte view) that is one more store per update, and the stack slots and the
-- register pressure they cause spilled the loop's cursors. With the copy in the slow path's own block, vx stays in a register.
-- GOURDON 1e15, the counted cull of Sieve.Cull8 (bench/h22-8): 7% fewer cycles.
--
-- VEC-REC slice 2 (docs/notes/VEC-REC.md): the same for records and tuples, and for `push`. A struct whose address is taken lives in memory:
-- it was stored there field by field and copied into the vector 16 bytes at a time, which waits for those stores (records with a reference:
-- 3.5 to 4 times the cycles). Elements of one word keep the old text.
--
-- FIRMIANA_NO_COLD_STORE=1: the old text everywhere.
module Firmiana.Mono.CGen.ColdStore
  ( coldSet
  , coldPush
  )
  where


import System.Environment (lookupEnv)
import System.IO.Unsafe (unsafePerformIO)

import Firmiana.DevBuild (production)
import Firmiana.Mono.Class (Class(..))
import Firmiana.Mono.VecStore (Store(..))


coldOn :: () -> Bool
coldOn () =
  production () && coldOnEnv


{-# NOINLINE coldOnEnv #-}
coldOnEnv :: Bool
coldOnEnv = unsafePerformIO (fmap (/= Just "1") (lookupEnv "FIRMIANA_NO_COLD_STORE"))


-- | does the slow path get a copy: an element of this store and class?
cold :: Store -> Class -> Bool
cold st c =
  case (st, c) of
    (Narrow _, _) -> coldOn ()
    (_, CStruct _) -> coldOn ()
    _ -> False


-- | the slow path statement (starting with `else`) of a checked update: store and class of the element, its C type, the vector's variable,
-- the index, the variable of the value, the site string
coldSet :: Store -> Class -> String -> String -> String -> String -> String -> String
coldSet st c ty t i val wh =
  slow (cold st c) ty val (\v -> t ++ " = fmn_vector_set(" ++ i ++ ", &" ++ v ++ ", " ++ t ++ ", " ++ wh ++ ");")


-- | the same for a push
coldPush :: Store -> Class -> String -> String -> String -> String -> String
coldPush st c ty t val wh =
  slow (cold st c) ty val (\v -> t ++ " = fmn_vector_push(&" ++ v ++ ", " ++ t ++ ", " ++ wh ++ ");")


slow :: Bool -> String -> String -> (String -> String) -> String
slow copy ty val call =
  if copy
    then "else { " ++ ty ++ " c_" ++ val ++ " = " ++ val ++ "; " ++ call ("c_" ++ val) ++ " }"
    else "else " ++ call val
