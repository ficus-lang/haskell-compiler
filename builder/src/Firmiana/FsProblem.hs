{-# LANGUAGE OverloadedStrings #-}
-- | ERR-7: file system failures that used to reach the user as a raw exception.
module Firmiana.FsProblem
  ( currentDirectory
  , permissionReport
  )
  where


import qualified Control.Exception as E
import qualified System.Directory as Dir
import qualified System.Exit as Exit
import qualified System.IO as IO
import System.IO.Error (ioeGetFileName, isDoesNotExistError, isPermissionError)

import qualified Reporting.Doc as D


-- | elm/compiler#2237: the directory that the command runs in may have been deleted or renamed
currentDirectory :: IO FilePath
currentDirectory =
  do  result <- E.try Dir.getCurrentDirectory
      case result of
        Right dir ->
          return dir

        Left e | isDoesNotExistError e ->
          do  show_ $ report "NO CURRENT DIRECTORY"
                [ D.reflow "The directory that you are in does not exist anymore. It was deleted or renamed after your terminal went into it."
                , D.reflow "Move to a directory that exists (for example with `cd ..`, then back into your project) and try again."
                ]
              Exit.exitFailure

        Left e ->
          E.throwIO e


-- | elm/compiler#2042: Nothing for other exceptions
permissionReport :: E.SomeException -> Maybe (IO ())
permissionReport exception =
  case E.fromException exception of
    Just e ->
      case (isPermissionError e, ioeGetFileName e) of
        (True, Just path) ->
          Just $ show_ $ report "PERMISSION DENIED"
            [ D.reflow "I do not have permission to use this file or folder:"
            , D.indent 4 $ D.red $ D.fromChars path
            , D.reflow "Check its permissions and those of the folders around it. If it is where the output goes, you can also choose another place with --output."
            ]

        _ ->
          Nothing

    _ ->
      Nothing


report :: String -> [D.Doc] -> D.Doc
report title docs =
  D.stack $
    [ D.dullcyan $ D.fromChars $ "-- " ++ title ++ " " ++ replicate (80 - 4 - length title) '-' ]
    ++ docs
    ++ [""]


show_ :: D.Doc -> IO ()
show_ doc =
  do  isTerminal <- IO.hIsTerminalDevice IO.stderr
      if isTerminal then D.toAnsi IO.stderr doc else IO.hPutStr IO.stderr (D.toString doc)
