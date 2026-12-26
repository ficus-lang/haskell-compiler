{-# OPTIONS_GHC -Wall #-}
-- | Firmiana (CACHE-4): cached build files say which Firmiana build made them. Every Firmiana reports Elm's version, 0.19.3, so
-- without this a newer Firmiana reads the files of an older one.
--
-- The stamp is a header of the two files that other cache files hang from:
--
-- * `d.dat` of a project's cache directory (elm-stuff/0.19.3-firmiana*). When it is not this build's (another stamp, none,
--   a damaged one, or no `d.dat`), `checkProject` removes every cache file of the directory before any is read. The stamp
--   is inside `d.dat`, not beside it: a Firmiana without stamps cannot decode a stamped `d.dat`, so it makes a new one, without
--   a stamp, and what it wrote is removed by the next build here.
-- * `artifacts-firmiana.dat` of a package: `readStamped` compares the header before it decodes, and the header and the content
--   are one file, so that two builds sharing a package home never pair one's stamp with the other's content.
--
-- Cache files are written whole (a temporary file, then a rename): a stopped build leaves the old file or none.
module Firmiana.CacheStamp
  ( readStamped
  , writeStamped
  , writeStamped_
  , writeWhole
  , writeWhole_
  , checkProject
  , removeOldTemporaries
  )
  where


import Control.Monad (when)
import qualified Control.Exception as E
import qualified Data.ByteString as BS
import qualified Data.ByteString.Builder as B
import qualified Data.ByteString.Char8 as BS8
import qualified Data.IORef as IORef
import qualified Data.List as List
import qualified Data.Set as Set
import qualified Data.Time.Clock as Time
import qualified System.Directory as Dir
import qualified System.Environment as Env
import qualified System.FilePath as FP
import System.FilePath ((</>))
import qualified System.IO as IO
import qualified System.IO.Error as IOE
import System.IO.Unsafe (unsafePerformIO)

import qualified Bytes.Decode as D
import qualified File
import qualified Firmiana.BuildInfo as BuildInfo
import qualified Firmiana.Dist as Dist



-- STAMP


-- The first four bytes are 0xFF: a Firmiana without stamps fails on them early.
{-# NOINLINE header #-}
header :: BS.ByteString
header =
  unsafePerformIO $
    do  build <- stampText
        return (BS.pack [0xFF, 0xFF, 0xFF, 0xFF] <> BS8.pack ("firmiana-stamp " ++ build ++ "\n"))


-- | version and commit; a commit that does not say which sources were built (+dirty, unknown) needs the executable's
-- size and time too
stampText :: IO String
stampText =
  do  let commit = BuildInfo.buildCommit
      let named = Dist.firmianaVersion ++ " " ++ commit
      if commit /= "unknown" && not ("+dirty" `List.isSuffixOf` commit)
        then return named
        else
          do  exe <- Env.getExecutablePath
              size <- Dir.getFileSize exe
              time <- Dir.getModificationTime exe
              return (named ++ " " ++ show size ++ " " ++ show time)



-- READ


-- | `Nothing` for no file, another stamp, or a file that does not decode: the caller makes it again. No message.
readStamped :: D.Decoder a -> FilePath -> IO (Maybe a)
readStamped decoder path =
  do  there <- Dir.doesFileExist path
      if not there
        then return Nothing
        else
          do  bytes <- BS.readFile path      -- strict: no handle stays open
              case BS.stripPrefix header bytes of
                Nothing -> return Nothing
                Just rest -> either (const Nothing) Just <$> D.fromByteString decoder rest


hasStamp :: FilePath -> IO Bool
hasStamp path =
  do  there <- Dir.doesFileExist path
      if not there
        then return False
        else IO.withBinaryFile path IO.ReadMode $ \handle ->
          (== header) <$> BS.hGet handle (BS.length header)



-- WRITE


writeStamped :: File.Writer t -> FilePath -> (a -> B.Builder) -> a -> IO ()
writeStamped writer path encode value =
  File.writeWith writer path (replace path (B.byteString header <> encode value))


writeStamped_ :: File.Writer t -> FilePath -> (a -> B.Builder) -> a -> IO ()
writeStamped_ writer path encode value =
  File.writeWith_ writer path (replace path (B.byteString header <> encode value))


writeWhole :: File.Writer t -> FilePath -> (a -> B.Builder) -> a -> IO ()
writeWhole writer path encode value =
  File.writeWith writer path (replace path (encode value))


writeWhole_ :: File.Writer t -> FilePath -> (a -> B.Builder) -> a -> IO ()
writeWhole_ writer path encode value =
  File.writeWith_ writer path (replace path (encode value))


replace :: FilePath -> B.Builder -> IO ()
replace path builder =
  do  let dir = FP.takeDirectory path
      Dir.createDirectoryIfMissing True dir
      cleanFolder dir
      isDirectory <- Dir.doesDirectoryExist path
      if isDirectory
        then IO.withBinaryFile path IO.WriteMode $ \_ -> return ()      -- fails, naming the file itself
        else
          E.bracketOnError
            (namedFile path (IO.openBinaryTempFileWithDefaultPermissions dir ("new" ++ temporary)))
            -- R2c-small 3: on a full disk `hClose` throws again (the buffer is flushed there): the temporary file goes anyway
            (\(temp, handle) -> ignoring (IO.hClose handle) `E.finally` ignoring (Dir.removeFile temp))
            (\(temp, handle) ->
              do  IO.hSetBuffering handle (IO.BlockBuffering Nothing)
                  B.hPutBuilder handle builder
                  IO.hClose handle
                  Dir.renameFile temp path)


ignoring :: IO () -> IO ()
ignoring action =
  do  _ <- E.try action :: IO (Either E.SomeException ())
      return ()


-- | R2c-small 3: the temporary files that a build stopped by a full disk (or killed) left in a folder that is written to: a package's
-- folder has nothing else that removes them (`checkProject` does it in a project). Once per folder and process; only those older
-- than an hour: another build may be writing one right now.
cleanFolder :: FilePath -> IO ()
cleanFolder dir =
  do  first <- IORef.atomicModifyIORef' cleaned (\seen -> if Set.member dir seen then (seen, False) else (Set.insert dir seen, True))
      when first (removeOldTemporaries dir)


{-# NOINLINE cleaned #-}
cleaned :: IORef.IORef (Set.Set FilePath)
cleaned = unsafePerformIO (IORef.newIORef Set.empty)


-- | the `*.firmiana-tmp` files of a folder that are more than an hour old; every error is ignored
removeOldTemporaries :: FilePath -> IO ()
removeOldTemporaries dir =
  ignoring $
    do  names <- Dir.listDirectory dir
        now <- Time.getCurrentTime
        mapM_ (old now) [ dir </> n | n <- names, FP.takeExtension n == temporary ]
  where
    old now file =
      ignoring $
        do  there <- Dir.doesFileExist file
            when there $
              do  time <- Dir.getModificationTime file
                  when (Time.diffUTCTime now time > 3600) (Dir.removeFile file)


-- | A folder that takes no new file fails with the folder's name; the report should name the file that was to be written.
namedFile :: FilePath -> IO a -> IO a
namedFile path action =
  E.catch action $ \e ->
    if IOE.isPermissionError e
      then E.throwIO (IOE.ioeSetFileName e path)
      else E.throwIO e


temporary :: String
temporary =
  ".firmiana-tmp"



-- PROJECT


-- | Called with the project's lock held, before the build reads anything in `dir`. `d.dat` goes first: a stop between two
-- removals leaves no `d.dat`, so the next build removes the rest. `i.dat` and `o.dat` must be there too: they are written
-- beside `d.dat`, and a build stopped there may have left only `d.dat`.
checkProject :: FilePath -> IO ()
checkProject dir =
  do  stamped <- hasStamp (dir </> "d.dat")
      others <- mapM (Dir.doesFileExist . (dir </>)) ["i.dat", "o.dat"]
      when (not (stamped && and others)) $
        do  remove (dir </> "d.dat")
            names <- Dir.listDirectory dir
            mapM_ (remove . (dir </>)) (filter isCacheFile names)


isCacheFile :: FilePath -> Bool
isCacheFile name =
  name `elem` ["i.dat", "o.dat", "firmiana-iface", "firmiana-backend"]
  || FP.takeExtension name `elem` [".elmi", ".elmo", temporary]


-- a file only: a directory of one of these names is left for the write to report
remove :: FilePath -> IO ()
remove path =
  do  there <- Dir.doesFileExist path
      when there $ Dir.removeFile path
