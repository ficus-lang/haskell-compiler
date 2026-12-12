{-# LANGUAGE OverloadedStrings #-}
-- | ERR-7: file system failures that used to reach the user as a raw exception.
module Ficus.FsProblem
  ( currentDirectory
  )
  where


import qualified Control.Exception as E
import qualified System.Directory as Dir
import qualified System.Exit as Exit
import qualified System.IO as IO
import System.IO.Error (isDoesNotExistError)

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
