{-# LANGUAGE ForeignFunctionInterface #-}
module Chmod
  ( chmod
  )
  where

-- T5-E1: the chmod of GuiApp, alone, so that the port writes it by hand (firmiana-tools/t5/kernel/Terminal/Chmod.fmn,
-- Kernel.IO.setMode). The mode is an Int there: a literal at CMode has no Firmiana type.

import Foreign.C.Error (throwErrnoPathIfMinus1_)
import Foreign.C.String (CString)
import Foreign.C.Types (CInt(..))
import qualified GHC.Foreign
import GHC.IO.Encoding (getFileSystemEncoding)
import System.Posix.Types (CMode(..))


-- the mode is exactly 0755 whatever the umask (System.Directory sets the owner's bits only)
foreign import ccall unsafe "chmod" c_chmod :: CString -> CMode -> IO CInt


chmod :: FilePath -> Int -> IO ()
chmod path mode =
  do  encoding <- getFileSystemEncoding
      GHC.Foreign.withCString encoding path $ \cpath ->
        throwErrnoPathIfMinus1_ "chmod" path (c_chmod cpath (fromIntegral mode))
