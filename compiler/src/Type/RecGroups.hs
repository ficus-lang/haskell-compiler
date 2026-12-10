module Type.RecGroups
  ( RecGroups(..)
  , new
  , sawGroup
  , checkElm
  )
  where


-- Ficus (FIX-tyext): how the types of a recursive group without annotations are generalized.
--
-- A `.fic` module gets standard Hindley-Milner: the whole group is generalized together (the fix of elm/compiler#2274,
-- Type.Constrain.Expression.recDefsHelp).
--
-- Elm 0.19.3 does it differently (the variables of one definition are generalized too early), and so rejects programs
-- like a group of two functions used at two element types. A `.elm` module must accept no more than Elm 0.19.3, but the
-- 0.19.3 constraints alone are unsound (#2274). So a `.elm` module with such a group is checked twice: the sound way
-- first (it gives the types), then the 0.19.3 way, whose errors reject the module.

import Data.IORef (IORef, newIORef, readIORef, writeIORef)


data RecGroups =
  RecGroups
    { _elm019 :: !Bool            -- ^ make the constraints as Elm 0.19.3 does
    , _seen :: !(IORef Bool)      -- ^ some group has two or more definitions without an annotation
    }


new :: Bool -> IO RecGroups
new elm019 =
  RecGroups elm019 <$> newIORef False


sawGroup :: RecGroups -> IO ()
sawGroup groups =
  writeIORef (_seen groups) True


-- | The first argument tells a `.fic` module; the second runs the type check with the given way of making constraints.
checkElm :: Bool -> (RecGroups -> IO (Either e a)) -> IO (Either e a)
checkElm fic check =
  do  sound <- new False
      result <- check sound
      seen <- readIORef (_seen sound)
      case result of
        Right _ | seen && not fic ->
          do  elm <- check =<< new True
              return (either Left (const result) elm)

        _ ->
          return result
