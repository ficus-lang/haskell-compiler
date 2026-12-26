{-# OPTIONS_GHC -Wall #-}
-- | Firmiana JS-b (build reuse): which backend wrote the object files (`.elmo`) of a project's modules.
--
-- A build to C (typed output) always compiles every module again, and writes objects that were not elaborated for JavaScript
-- (no `$jsElab2` stamp, Firmiana.JsElab). A build to JavaScript reuses an unchanged module's objects, so right after a build to C it
-- would read those and refuse the program. The file `firmiana-backend` in elm-stuff says which backend wrote the objects: a build
-- to C writes `c` before it compiles anything; a build to JavaScript treats every cached module as stale while the file says `c`,
-- and writes `js` only after a build in which every module compiled (a failed build keeps `c`, so the next one rebuilds again).
-- No file (a project built by an older compiler, or never built) counts as `js`: as before.
module Firmiana.BackendMark
  ( recordC
  , recordJs
  , jsStale
  )
  where


import qualified Control.Exception as E
import qualified Data.ByteString.Char8 as BS
import qualified System.Directory as Dir
import qualified System.FilePath as FP

import qualified Root as R


markFile :: R.Stuff -> FilePath
markFile stuff =
  FP.takeDirectory (R.details stuff) FP.</> "firmiana-backend"


write :: R.Stuff -> String -> IO ()
write stuff text =
  do  Dir.createDirectoryIfMissing True (FP.takeDirectory (markFile stuff))
      BS.writeFile (markFile stuff) (BS.pack text)


-- | a build to C starts: the objects it writes are not JavaScript's
recordC :: R.Stuff -> IO ()
recordC stuff =
  write stuff "c\n"


-- | a build to JavaScript compiled every module: the objects are JavaScript's again
recordJs :: R.Stuff -> IO ()
recordJs stuff =
  do  stale <- jsStale stuff
      if stale then write stuff "js\n" else return ()


-- | in a build to JavaScript: the cached objects were written by a build to C
jsStale :: R.Stuff -> IO Bool
jsStale stuff =
  do  r <- E.try (BS.readFile (markFile stuff)) :: IO (Either E.IOException BS.ByteString)   -- strict: no handle stays open
      case r of
        Right text -> return (BS.takeWhile (/= '\n') text == BS.pack "c")
        Left _ -> return False
