{-# OPTIONS_GHC -Wall #-}
-- | Firmiana (FIX-tyext, elm/compiler#2368): which build last changed a module interface (`.elmi`) of a project.
--
-- A build writes each new `.elmi` as soon as its module is compiled, and `d.dat` (which says what every module was
-- compiled against) only at the end. A build that stops in between leaves new interfaces beside an old `d.dat`. The next
-- build compiles the changed module again, finds its interface equal to the one on disk, and so does not check the
-- modules that import it: a program with a type error is accepted.
--
-- So before a new interface is written, the number of the build goes into `firmiana-iface` in elm-stuff. A `d.dat` of an
-- earlier build than that is older than some interface: its list of compiled modules is not used, and every module of
-- the project is compiled again.
module Firmiana.IfaceMark
  ( record
  , newerThan
  , clear
  )
  where


import Control.Monad (when)
import qualified Control.Exception as E
import qualified Data.ByteString.Builder as B
import qualified Data.ByteString.Char8 as BS
import Data.Word (Word64)
import qualified System.Directory as Dir
import qualified System.FilePath as FP
import Text.Read (readMaybe)

import qualified File
import qualified Root as R


markFile :: R.Stuff -> FilePath
markFile stuff =
  FP.takeDirectory (R.details stuff) FP.</> "firmiana-iface"


-- | the build with this number is about to write a changed interface
record :: File.Writer t -> R.Stuff -> Word64 -> IO ()
record writer stuff build =
  File.writeBuilder writer (markFile stuff) (B.word64Dec build <> B.char7 '\n')


-- | `Just n` when the `d.dat` of build `build` cannot be trusted; `n` is the highest build number seen.
-- No file (never built, or built by an older compiler) means nothing is known against it.
newerThan :: R.Stuff -> Word64 -> IO (Maybe Word64)
newerThan stuff build =
  do  r <- E.try (BS.readFile (markFile stuff)) :: IO (Either E.IOException BS.ByteString)   -- strict: no handle stays open
      return $
        case r of
          Left _ -> Nothing
          Right text ->
            case readMaybe (BS.unpack (BS.takeWhile (/= '\n') text)) of
              Just mark | mark <= build -> Nothing
                        | otherwise -> Just mark
              Nothing -> Just build        -- cut short by a stopped build


-- | `d.dat` is being made anew, with no compiled modules
clear :: R.Stuff -> IO ()
clear stuff =
  do  there <- Dir.doesFileExist (markFile stuff)
      when there $ Dir.removeFile (markFile stuff)
