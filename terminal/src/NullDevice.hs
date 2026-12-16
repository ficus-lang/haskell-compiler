module NullDevice
  ( path
  )
  where

-- WIN-D: the file that takes everything and keeps nothing. (`--output=/dev/null` is a name that Make knows on every system.)

import qualified System.Info as Info


path :: FilePath
path =
  if Info.os == "mingw32" then "NUL" else "/dev/null"
