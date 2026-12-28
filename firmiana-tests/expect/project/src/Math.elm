module Math exposing (double)

{-| A doc comment that shows the syntax is no pragma: {-# EXPECT False #-}
-}

import Dict


double : Int -> Int
double x =
    x * factor



{-# EXPECT double 2 == 4 #-}
{- # EXPECT double 3 == 6 # -}


factor =
    2


{-# EXPECT factor == 2 #-}
{-# EXPECT Debug.toString factor == "2" #-}
{-# EXPECT double 5 == 11 #-}
{-# EXPECT
    List.map double
        [ 1, 2 ]
        == [ 2, 5 ]
#-}
{- # EXPECT
      double 1 /= 2
   # -}
{-# EXPECT List.isEmpty [ factor ] #-}
{-# EXPECT double 1 == 2 && double 2 == 5 #-}
{-# EXPECT [] == [] #-}
{-# EXPECT Dict.empty /= Dict.empty #-}
{-# EXPECT Just "é\n\t" == Nothing #-}


string =
    "{-# EXPECT False #-}"


multi =
    """
{-# EXPECT False #-}
"""


quote =
    '"'



-- {-# EXPECT False #-}
{- outer {-# EXPECT False #-} comment -}
  {-# EXPECT False -}
  {- # EXPECTATIONS # -}
  {-# EXPECT f "{-" #-} -}
{-# EXPECT quote == '"' && string /= multi #-}
