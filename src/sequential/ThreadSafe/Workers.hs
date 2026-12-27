-- CS-7, cabal flag `sequential`: the list is one part, and the caller does the work. See src/threaded/ThreadSafe/Workers.hs.
module ThreadSafe.Workers
  ( mapParts
  )
  where


mapParts :: (b -> ()) -> ([a] -> b) -> [a] -> IO [b]
mapParts _ f xs =
  return (if null xs then [] else [f xs])
