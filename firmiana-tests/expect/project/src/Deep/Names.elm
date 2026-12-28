module Deep.Names exposing (fmnExpect1)

import Dict as FmnExpectDebug
import Math


fmnExpect1 : Int
fmnExpect1 =
    1


{-# EXPECT fmnExpect1 + FmnExpectDebug.size FmnExpectDebug.empty == Math.double 1 #-}
