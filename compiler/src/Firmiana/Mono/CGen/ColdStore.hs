{-# OPTIONS_GHC -Wall #-}
-- | H22-8: the slow path of a checked Vector update of a NARROW element (a sized type at its natural width, G30: Word8, Int8, Word16,
-- Int16, Word32, Int32, Float32) takes the address of its own copy of the value, not of the value the fast path stores.
--
-- The update is `if (<unique and in range>) data[i] = vx; else v = fmn_vector_set(i, &vx, v, ...);`. Because `&vx` is taken, GCC keeps
-- vx in a stack slot and writes it there on every update, also when the fast path is taken; in a hot loop of byte or 16 bit stores
-- (the culling of the prime programs on Vector.fromWord64s's byte view) that is one more store per update, and the stack slots and the
-- register pressure they cause spilled the loop's cursors. With the copy in the slow path's own block, vx stays in a register.
-- GOURDON 1e15, the counted cull of Sieve.Cull8 (bench/h22-8): 7% fewer cycles. Other element types keep the old text (no program
-- without a narrow vector update changes).
--
-- FIRMIANA_NO_COLD_STORE=1: the old text everywhere.
module Firmiana.Mono.CGen.ColdStore
  ( coldSet
  )
  where


import System.Environment (lookupEnv)
import System.IO.Unsafe (unsafePerformIO)

import Firmiana.DevBuild (production)
import Firmiana.Mono.VecStore (Store(..))


coldOn :: () -> Bool
coldOn () =
  production () && coldOnEnv


{-# NOINLINE coldOnEnv #-}
coldOnEnv :: Bool
coldOnEnv = unsafePerformIO (fmap (/= Just "1") (lookupEnv "FIRMIANA_NO_COLD_STORE"))


-- | the slow path statement (starting with `else`) of a checked update: store, C type of the element, the vector's variable, the
-- index, the variable of the value, the site string
coldSet :: Store -> String -> String -> String -> String -> String -> String
coldSet st ty t i val wh =
  case st of
    Narrow _ | coldOn () ->
      "else { " ++ ty ++ " c_" ++ val ++ " = " ++ val ++ "; " ++ t ++ " = fmn_vector_set(" ++ i ++ ", &c_" ++ val ++ ", " ++ t ++ ", " ++ wh ++ "); }"
    _ ->
      "else " ++ t ++ " = fmn_vector_set(" ++ i ++ ", &" ++ val ++ ", " ++ t ++ ", " ++ wh ++ ");"
