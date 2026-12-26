module KernelCases where

import qualified BenchSize as Bench
import qualified KernelBench as Bench
import qualified KernelBytes as Bytes
import qualified KernelCodes as Codes
import qualified KernelLazy as Lazy
import qualified KernelLibrary as Library
import qualified KernelLoopback as Loopback
import qualified KernelNames as Names
import qualified KernelParser as Parser
import qualified KernelPatterns as Patterns
import qualified PilotPure as Pure
import qualified PilotUnify as Unify


allLines :: IO [String]
allLines =
  if Bench.setting 0 == 0 then cases else fmap (: []) (Bench.bench (Bench.setting 0) (Bench.setting 1))


cases :: IO [String]
cases =
  do  names <- Names.ioLines
      decoded <- Bytes.decodeLines
      garbage <- Bytes.garbageLines
      chomps <- Parser.chompLines
      parsed <- Parser.parserLines
      texts <- Parser.stringLines
      pures <- Pure.pureLines
      lazies <- Lazy.lazyLines
      codes <- Codes.codeLines
      return (concat
        [ map ("String " ++) Names.stringLines, map ("Utf8 " ++) Names.utf8Lines, map ("Prim " ++) Names.nameLines, map ("Names " ++) names, map ("Patterns " ++) Patterns.patternLines
        , map ("ByteString " ++) Bytes.byteStringLines, map ("Builder " ++) Bytes.builderLines, map ("Literals " ++) Bytes.literalLines
        , map ("Encode " ++) Bytes.encodeLines, map ("Decode " ++) decoded, map ("Decode " ++) garbage
        , map ("Chomp " ++) chomps, map ("Cursor " ++) Parser.cursorLines, map ("Parser " ++) parsed, map ("Text " ++) texts, map ("Pure " ++) pures, map ("Unify " ++) Unify.unifyLines, map ("Library " ++) Library.libraryLines, map ("Lazy " ++) lazies, map ("Codes " ++) codes
        , map ("Loopback " ++) Loopback.loopbackLines
        ])
