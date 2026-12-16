{-# LANGUAGE OverloadedStrings #-}
module Commands
  ( intro
  , outro
  , init
  , make
  , versionCmd
  , stack
  , reflow
  )
  where

-- T5-E1: `init`, `make` and `version`, out of Main, so that SelfMain (the translated compiler's main) has them too.

import Prelude hiding (init)
import qualified Data.List as List
import qualified Text.PrettyPrint.ANSI.Leijen as P

import qualified Ficus.Dist as Dist
import Terminal
import Terminal.Helpers

import qualified GuiApp
import qualified Init
import qualified InitFiles
import qualified Make
import qualified Native
import qualified Win64



-- INTRO


intro :: P.Doc
intro =
  P.vcat
    [ P.fillSep
        ["Hi,","thank","you","for","trying","out"
        ,P.green "Ficus"
        ,P.green (P.text Dist.ficusVersion) <> "."
        ,"I hope you like it!"
        ]
    , P.black (P.text Dist.ficusVersionText)
    , ""
    , P.black "-------------------------------------------------------------------------------"
    , P.black "I highly recommend working through <https://guide.elm-lang.org> to get started."
    , P.black "It teaches many important concepts, including how to use `ficus` in the terminal."
    , P.black "-------------------------------------------------------------------------------"
    ]


outro :: P.Doc
outro =
  P.fillSep $ map P.text $ words $
    "This is a private pre-release: report problems as README-TESTERS.md says. Ficus is\
    \ based on Elm 0.19.3, so the Elm guide and the Elm community are good places to learn."



-- INIT


init :: Terminal.Command
init =
  let
    summary =
      "Start a Ficus project. It creates a starter elm.json file and\
      \ provides a link explaining what to do from there."

    details =
      "The `init` command helps start Ficus projects:"

    example =
      reflow
        "It will ask permission to create an elm.json file, the one thing common\
        \ to all Elm projects. It also provides a link explaining what to do from there.\
        \ Ficus: an application also gets src/Main.fic, a small working program, and a .gitignore."

    initFlags =
      flags InitFiles.Flags
        |-- onOff "package" "Ficus: start a package (elm.json of type package, depending on elm/core) instead of an application."
  in
  Terminal.command "init" (Common summary) details example noArgs initFlags Init.run



-- MAKE


make :: Terminal.Command
make =
  let
    details =
      "The `make` command compiles Ficus code. Without --output: a command line program (Cli.program)\
      \ gives a native executable named after its file (NAME.wasm with --target=wasm); any other single .fic\
      \ file gives index.html, WebAssembly if wasi-sdk 34.x is found, else JavaScript with a notice; a .elm\
      \ file gives index.html in JavaScript, as Elm does (WebAssembly with --target=wasm). --debug and\
      \ --target=native give the JavaScript index.html; several page entry files give elm.js."

    example =
      stack
        [ reflow
            "For example:"
        , P.indent 4 $ P.green "ficus make src/Main.fic"
        , reflow
            "This compiles src/Main.fic to index.html (see above for what is inside it)."
        ]

    makeFlags =
      flags Make.Flags
        |-- onOff "debug" "Turn on the time-travelling debugger. It allows you to rewind and replay events. The events can be imported/exported into a file, which makes for very precise bug reports!"
        |-- onOff "optimize" "Turn on optimizations to make code smaller and faster. For example, the compiler renames record fields to be as short as possible and unboxes values to reduce allocation."
        |-- flag "output" Make.output "Specify the output file; its name decides the kind. x.js and x.html are JavaScript (x.html with --target=wasm is a WebAssembly page); a name without an extension is a native executable (with --target=win64, NAME or NAME.exe writes the Windows program NAME.exe); x.c is C; x.wasm is a WASI command; x.mjs is a WebAssembly module with its JavaScript; x.gui is a desktop app (Linux x86-64: your program compiled to native code and linked with the Ficus GUI host; with --target=wasm, the generic host with the WebAssembly page inside; with --target=win64 or win64-wasm, the same for Windows, written as x.exe); /dev/null generates nothing."
        |-- flag "report" Make.reportType "You can say --report=json to get error messages as JSON. This is only really useful if you are an editor plugin. Humans should avoid it!"
        |-- flag "docs" Make.docsFile "Generate a JSON file of documentation for a package. Eventually it will be possible to preview docs with `reactor` because it is quite hard to deal with these JSON files directly."
        |-- onOff "rc" "Ficus: with --output=x.c, count references (dup/drop, stage iv). This is the default."
        |-- onOff "no-rc" "Ficus: with --output=x.c, do not count references: the program never frees (the oracle of the counted build)."
        |-- flag "cc" Native.ccParser "Ficus: the C compiler for --output=NAME (an executable: a name without an extension). The default is $CC, else cc; with --target=win64 it is $FICUS_CC, else x86_64-w64-mingw32-clang. With --debug the executable is built with -O0 -g instead of -O2."
        |-- flag "target" Win64.targetParser "Ficus: --target=wasm, native, win64 (a Windows x86-64 program, cross-built with a mingw-w64 UCRT compiler such as llvm-mingw) or win64-wasm (with --output=x.gui: the WebAssembly page in the Windows host). WebAssembly needs wasi-sdk 34.x: in WASI_SDK_PATH when that is set, else in <bin>/../share/ficus/wasi-sdk or /opt/wasi-sdk. Without --target the output name decides (see --output); without --output see the description above."
        |-- flag "id" GuiApp.idParser "Ficus: with --output=x.gui, the app id, which names the app's stored data. The default comes from the output name."
        |-- flag "dom-recover" Make.domRecoverParser "Ficus: --dom-recover=on makes a browser program's virtual DOM survive DOM changes made outside it (browser extensions such as translators and password managers): the children on a patch's way are checked, and rendered again when they differ. On by default for WebAssembly, off for JavaScript (where it costs about 30% of a DOM-heavy frame; WebAssembly about 9%)."
  in
  Terminal.command "make" Uncommon details example (zeroOrMore elmFile) makeFlags Make.run



-- HELPERS


stack :: [P.Doc] -> P.Doc
stack docs =
  P.vcat $ List.intersperse "" docs


reflow :: String -> P.Doc
reflow string =
  P.fillSep $ map P.text $ words string



-- VERSION


versionCmd :: Terminal.Command
versionCmd =
  let
    summary = "Show the Ficus version, commit and date. (`--version` prints 0.19.3, as Elm does.)"
    details = "The `version` command prints the Ficus version, the commit and the date of this build:"
    example = reflow "`ficus --version` prints 0.19.3 on purpose, so tools that parse Elm's version keep working."
  in
  Terminal.command "version" (Common summary) details example noArgs noFlags (\() () -> putStrLn Dist.ficusVersionText)
