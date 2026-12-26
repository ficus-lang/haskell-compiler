module WinHost
  ( onWindows
  , commandWords
  , withExe
  , besideDir
  , besideCompiler
  , batchProblem
  , percentNote
  , noCompiler
  , exitText
  , endedByCtrlC
  , ccHelp
  )
  where

-- WIN-D3 (docs/notes/WIN-D.md): what `fmn` does differently when it runs on Windows itself: the C compiler's name and place, batch files,
-- the exit codes of programs. `onWindows` guards every use: nothing here changes what fmn does on another system.

import qualified Data.Char as Char
import qualified Data.List as List
import qualified System.Directory as Dir
import qualified System.Environment as Env
import qualified System.FilePath as FP
import qualified System.Info as Info


onWindows :: Bool
onWindows =
  Info.os == "mingw32"



-- THE COMMAND OF --cc, FIRMIANA_CC AND CC


-- | the words of a compiler command. On Windows a folder often has a space in its name (C:\Program Files), so there a text that names a
-- file is one word, and the program can stand in quotes
commandWords :: String -> IO [String]
commandWords text
  | not onWindows = return (words text)
  | otherwise =
      case dropWhile Char.isSpace text of
        '"' : rest ->
          let (prog, more) = break (== '"') rest in
          return ([ prog | not (null prog) ] ++ words (drop 1 more))
        plain ->
          do  let whole = List.dropWhileEnd Char.isSpace plain
              there <- if FP.takeFileName whole == whole then return False else Dir.doesFileExist (withExe whole)
              return (if there then [whole] else words text)


-- | the file of a program's path: .exe is added unless it has an extension of a program (clang-19.1 has none)
withExe :: FilePath -> FilePath
withExe path =
  if not onWindows || map Char.toLower (FP.takeExtension path) `elem` [ ".exe", ".com", ".bat", ".cmd" ] then path else path ++ ".exe"



-- LLVM-MINGW BESIDE FIRMIANA.EXE


-- | <bin>/../share/firmiana/llvm-mingw
besideDir :: IO FilePath
besideDir =
  do  exe <- Env.getExecutablePath
      return (FP.takeDirectory (FP.takeDirectory exe) FP.</> "share" FP.</> "firmiana" FP.</> "llvm-mingw")


besideCompiler :: FilePath -> FilePath
besideCompiler dir =
  dir FP.</> "bin" FP.</> "x86_64-w64-mingw32-clang.exe"



-- BATCH FILES


-- | cmd.exe runs a .bat or .cmd and interprets some characters of its arguments, with no way to write them that is always right. So such
-- an argument is refused (t5_win_proc.c does too, with less to say). Nothing, or the report
batchProblem :: FilePath -> [String] -> Maybe String
batchProblem prog args =
  case [ (c, arg) | isBatch, arg <- args, c <- take 1 (filter (`elem` "\"%!&|<>^\r\n") arg) ] of
    [] -> Nothing
    (c, arg) : _ ->
      Just ( "@@ BATCH FILE AS THE C COMPILER\n"
             ++ "The C compiler " ++ prog ++ " is a batch file. cmd.exe runs it, and would interpret the character " ++ shown c ++ " in\n"
             ++ "\n"
             ++ "    " ++ arg ++ "\n"
             ++ "\n"
             ++ "Name the compiler's .exe instead (--cc=PATH, FIRMIANA_CC or CC), or use names and folders without \" % ! & | < > ^" )
  where
    isBatch = onWindows && map Char.toLower (FP.takeExtension prog) `elem` [ ".bat", ".cmd" ]
    shown c = if c == '\r' || c == '\n' then "\"end of line\"" else [c]


-- | for the report of a build that failed: LLVM replaces each % in the name of a file it writes, as part of its temporary name
percentNote :: [FilePath] -> String
percentNote paths =
  if onWindows && any (elem '%') paths
    then "\n\nThe path has a % in it. LLVM's tools (clang, lld, llvm-windres) cannot write a file there: use a folder without %."
    else ""



-- TEXTS


-- | no compiler at all, or none that builds Windows programs; `dir`: besideDir
noCompiler :: FilePath -> String -> String
noCompiler dir why =
  "@@ NO C COMPILER\n"
  ++ "I need a C compiler for 64-bit Windows that uses the Universal CRT (UCRT), and " ++ why ++ ".\n"
  ++ "\n"
  ++ "Get llvm-mingw-20261202-ucrt-x86_64.zip from\n"
  ++ "\n"
  ++ "    https://github.com/mstorsjo/llvm-mingw/releases/tag/20261202\n"
  ++ "\n"
  ++ "unpack it, and rename and move the folder that is in it, so that this file exists:\n"
  ++ "\n"
  ++ "    " ++ besideCompiler dir ++ "\n"
  ++ "\n"
  ++ "Or put its bin folder on PATH, or name the compiler with --cc (or in FIRMIANA_CC or CC)."


-- | how a program ended that did not end well: Windows gives a crash as a large code (0xC0000005), which comes here as a negative number
exitText :: Int -> String
exitText n
  | n >= 0 = "exit code " ++ show n
  | onWindows = "exit code 0x" ++ hex 8 (n + 4294967296)
  | otherwise = "signal " ++ show (negate n)
  where
    hex k x = if k == (0 :: Int) then "" else hex (k - 1) (x `div` 16) ++ [ Char.toUpper (Char.intToDigit (x `mod` 16)) ]


-- | a child that Ctrl+C ended: SIGINT on Linux (-2); STATUS_CONTROL_C_EXIT (0xC000013A) on Windows (WIN-D4b-4)
endedByCtrlC :: Int -> Bool
endedByCtrlC n =
  if onWindows then n == -1073741510 else n == -2


-- | the help of `run --cc` and `test --cc`
ccHelp :: String
ccHelp =
  if onWindows
    then "The C compiler. The default is $FIRMIANA_CC, else $CC, else llvm-mingw in <bin>/../share/firmiana/llvm-mingw, else the one on PATH."
    else "The C compiler. The default is $CC, else cc."
