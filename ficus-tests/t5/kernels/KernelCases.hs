module KernelCases where

import qualified KernelBytes as Bytes
import qualified KernelNames as Names
import qualified KernelParser as Parser


allLines :: IO [String]
allLines =
  do  names <- Names.ioLines
      decoded <- Bytes.decodeLines
      garbage <- Bytes.garbageLines
      chomps <- Parser.chompLines
      parsed <- Parser.parserLines
      texts <- Parser.stringLines
      return (concat
        [ map ("String " ++) Names.stringLines, map ("Utf8 " ++) Names.utf8Lines, map ("Prim " ++) Names.nameLines, map ("Names " ++) names
        , map ("ByteString " ++) Bytes.byteStringLines, map ("Builder " ++) Bytes.builderLines, map ("Literals " ++) Bytes.literalLines
        , map ("Encode " ++) Bytes.encodeLines, map ("Decode " ++) decoded, map ("Decode " ++) garbage
        , map ("Chomp " ++) chomps, map ("Cursor " ++) Parser.cursorLines, map ("Parser " ++) parsed, map ("Text " ++) texts
        ])
