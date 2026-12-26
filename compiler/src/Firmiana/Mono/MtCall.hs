{-# OPTIONS_GHC -Wall #-}
module Firmiana.Mono.MtCall
  ( runtimeTask
  , onLoop
  , withoutWorkers
  )
  where


-- T1c-4 (docs/FFI-DESIGN.md FFI-D6; runtime/fmn_mt_call.h): where a synchronous `extern task` is called in an MT program. The user's C
-- runs on the loop thread: the entry of its task starts with FMN_MT_ON_LOOP, which on a worker hands the call over. The extern tasks of
-- the runtime's own modules (Cli, Clock, Console, FileSystem) are thread safe and stay on the worker. ST programs have neither text.


import qualified Data.List as List
import qualified Data.Set as Set

import qualified Firmiana.Mono.FileSystem as FileSystem
import qualified Firmiana.Mono.Io as Io


-- | the C symbol of a synchronous extern task of a runtime owned module, as the sources of the overlay declare them
runtimeTask :: String -> Bool
runtimeTask sym =
  Set.member sym runtimeTasks


runtimeTasks :: Set.Set String
runtimeTasks =
  Set.fromList
    [ takeWhile (/= '"') rest
    | source <- FileSystem.fileSystemSource True True : map snd Io.ioSources
    , line <- lines source
    , Just rest <- [List.stripPrefix "extern task \"" line]
    ]


-- | the first line of the entry of the extern task `sym` in an MT program: none for the runtime's own
onLoop :: Bool -> String -> [String]
onLoop mt sym
  | mt && not (runtimeTask sym) = [ "  " ++ mark ++ "(self);" ]
  | otherwise = []


mark :: String
mark = "FMN_MT_ON_LOOP"


-- | the macro in an MT program without Concurrent's scheduler (FIRMIANA_MT=1), which has one thread; `body` is the generated text
withoutWorkers :: String -> String
withoutWorkers body
  | (mark ++ "(") `List.isInfixOf` body = "#define " ++ mark ++ "(self) ((void)0)        /* T1c-4: one thread */\n"
  | otherwise = ""
