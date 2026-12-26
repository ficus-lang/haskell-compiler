{-# LANGUAGE ForeignFunctionInterface #-}
module ExecHost
  ( execHost
  )
  where

-- G1: this process becomes the GUI host (execv). WIN-D4a: out of GuiCmd; the translated compiler has this module by hand
-- (firmiana-tools/t5/kernel/Terminal/ExecHost.fmn), because a foreign import has no rule in t5.

import Foreign.C.Error (throwErrno)
import Foreign.C.String (CString)
import Foreign.C.Types (CInt(..))
import Foreign.Marshal.Array (withArray0)
import Foreign.Marshal.Utils (withMany)
import Foreign.Ptr (Ptr, nullPtr)
import qualified GHC.Foreign
import GHC.IO.Encoding (getFileSystemEncoding)
import System.IO (hFlush, stdout)
import qualified System.Process as Proc

import qualified CommandIO
import qualified WinHost


foreign import ccall unsafe "unistd.h execv" c_execv :: CString -> Ptr CString -> IO CInt

foreign import ccall unsafe "signal.h signal" c_signal :: CInt -> Ptr () -> IO (Ptr ())


-- | Linux: this process becomes the host (execv). Windows has no exec (WIN-D4c): the host is a child with this process's stdin, stdout and
-- stderr, Ctrl+C is the child's too (delegate_ctlc, as in `fmn run`), and this process ends with its exit code (also one of more than 8 bits)
execHost :: FilePath -> [String] -> IO a
execHost host args
  | WinHost.onWindows =
      do  hFlush stdout
          code <- Proc.withCreateProcess ((Proc.proc host args) { Proc.delegate_ctlc = True })
                    (\_ _ _ p -> Proc.waitForProcess p)
          CommandIO.exitAsProgram code
  | otherwise = execvHost host args


execvHost :: FilePath -> [String] -> IO a
execvHost host args =
  do  hFlush stdout
      encoding <- getFileSystemEncoding
      let withString = GHC.Foreign.withCString encoding
      withString host $ \path ->
        withMany withString (host : args) $ \argv ->
          withArray0 nullPtr argv $ \array ->
            do  _ <- c_signal 13 nullPtr     -- SIGPIPE back to its default: GHC ignores it, and exec would keep that
                _ <- c_execv path array
                throwErrno ("cannot run " ++ host)
