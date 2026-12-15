{-# LANGUAGE OverloadedStrings #-}
module Main
  ( main
  )
  where


import Prelude hiding (init)
import qualified Data.List as List
import qualified Text.PrettyPrint.ANSI.Leijen as P
import Text.Read (readMaybe)
import qualified System.Environment as Env

import qualified Ficus.Dist as Dist
import Terminal
import Terminal.Helpers

import qualified Bump
import qualified Develop
import qualified GuiApp
import qualified GuiCmd
import qualified Diff
import qualified FicusTest
import qualified Init
import qualified InitFiles
import qualified Install
import qualified Make
import qualified Native
import qualified Win64
import qualified Wasm
import qualified Publish
import qualified Repl
import qualified Run



-- MAIN


main :: IO ()
main =
  -- DX0: the arguments of `run` after `--` are the program's, not ours
  do  argStrings <- Env.getArgs
      case argStrings of
        "gui" : rest -> GuiCmd.run (GuiCmd.parse rest)     -- G1: before Terminal, the host's own flags pass through
        _ ->
          do  let (ours, progArgs) = case argStrings of
                                       "run" : rest -> let (before, after) = Run.splitArgs rest in ("run" : before, after)
                                       _ -> (argStrings, [])
              commands progArgs ours


commands :: [String] -> [String] -> IO ()
commands progArgs =
  Terminal.app intro outro
    [ repl
    , init
    , versionCmd
    , reactor
    , make
    , run progArgs
    , test
    , gui
    , install
    , bump
    , diff
    , publish
    ]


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



-- VERSION


versionCmd :: Terminal.Command
versionCmd =
  let
    summary = "Show the Ficus version, commit and date. (`--version` prints 0.19.3, as Elm does.)"
    details = "The `version` command prints the Ficus version, the commit and the date of this build:"
    example = reflow "`ficus --version` prints 0.19.3 on purpose, so tools that parse Elm's version keep working."
  in
  Terminal.command "version" (Common summary) details example noArgs noFlags (\() () -> putStrLn Dist.ficusVersionText)



-- REPL


repl :: Terminal.Command
repl =
  let
    summary =
      "Open up an interactive programming session. Type in Ficus expressions\
      \ like (2 + 2) or (String.length \"test\") and see if they equal four!"

    details =
      "The `repl` command opens up an interactive programming session:"

    example =
      reflow
        "Start working through <https://guide.elm-lang.org> to learn how to use this!\
        \ It has a whole chapter that uses the REPL for everything, so that is probably\
        \ the quickest way to get started."

    replFlags =
      flags Repl.Flags
        |-- flag "interpreter" interpreter "Path to a alternate JS interpreter, like node or nodejs."
        |-- onOff "no-colors" "Turn off the colors in the REPL. This can help if you are having trouble reading the values. Some terminals use a custom color scheme that diverges significantly from the standard ANSI colors, so another path may be to pick a more standard color scheme."
  in
  Terminal.command "repl" (Common summary) details example noArgs replFlags Repl.run


interpreter :: Parser String
interpreter =
  Parser
    { _singular = "interpreter"
    , _plural = "interpreters"
    , _parser = Just
    , _suggest = \_ -> return []
    , _examples = \_ -> return ["node","nodejs"]
    }



-- REACTOR


reactor :: Terminal.Command
reactor =
  let
    summary =
      "Compile code with a click. It opens a file viewer in your browser, and\
      \ when you click on a Ficus file, it compiles and you see the result."

    details =
      "The `reactor` command starts a local server on your computer:"

    example =
      reflow
        "After running that command, you would have a server at <http://localhost:8000>\
        \ that helps with development. It shows your files like a file viewer. If you\
        \ click on an Elm file, it will compile it for you! And you can just press\
        \ the refresh button in the browser to recompile things."

    reactorFlags =
      flags Develop.Flags
        |-- flag "port" port_ "The port of the server (default: 8000)"
  in
  Terminal.command "reactor" (Common summary) details example noArgs reactorFlags Develop.run


port_ :: Parser Int
port_ =
  Parser
    { _singular = "port"
    , _plural = "ports"
    , _parser = readMaybe
    , _suggest = \_ -> return []
    , _examples = \_ -> return ["3000","8000"]
    }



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



-- RUN (DX0)


run :: [String] -> Terminal.Command
run progArgs =
  let
    summary =
      "Ficus: build a program to a native executable and run it. Arguments\
      \ after -- go to the program."

    details =
      "The `run` command builds a temporary native executable and runs it:"

    example =
      stack
        [ P.indent 4 $ P.green "ficus run src/Main.fic -- some arguments"
        , reflow
            "The executable is built as `make --output=NAME` builds it, with the C compiler\
            \ of $CC (else cc) or --cc=PROG, and removed afterwards. The exit code is the\
            \ program's. The arguments after -- are the program's, and also its flags\
            \ (FIC_FLAGS) as a JSON list of strings."
        ]

    runFlags =
      flags Run.Flags
        |-- onOff "debug" "Build with -O0 -g instead of -O2."
        |-- flag "cc" Native.ccParser "The C compiler. The default is $CC, else cc."
  in
  Terminal.command "run" (Common summary) details example (require1 id elmFile) runFlags (Run.run progArgs)



-- TEST (TEST-1)


test :: Terminal.Command
test =
  let
    summary =
      "Ficus: run the tests of tests/ (elm-explorations/test) as elm-test does,\
      \ on native C or WebAssembly."

    details =
      "The `test` command builds the tests to a native executable and runs them:"

    example =
      stack
        [ P.indent 4 $ P.green "ficus test"
        , P.indent 4 $ P.green "ficus test tests/FooTests.elm --seed=7 --fuzz=1000"
        , reflow
            "The arguments are test files or directories (default: tests/). The exit code is 0\
            \ when all tests pass, 2 when one fails, 3 when the run is incomplete (Test.todo,\
            \ Test.only, Test.skip) and 1 on any other problem. A crash in a test ends the run."
        ]

    testFlags =
      flags FicusTest.Flags
        |-- flag "seed" FicusTest.seedParser "The seed of the fuzz tests. The default is a new random one."
        |-- flag "fuzz" FicusTest.fuzzParser "How many times each fuzz test runs. The default is 100."
        |-- flag "target" Wasm.targetParser "--target=wasm builds a .wasm and runs it with wasmtime (or $WASMTIME). The default is native C."
        |-- flag "cc" Native.ccParser "The C compiler. The default is $CC, else cc."
  in
  Terminal.command "test" (Common summary) details example (zeroOrMore testFile) testFlags FicusTest.run


testFile :: Parser FilePath
testFile =
  Parser
    { _singular = "test file"
    , _plural = "test files"
    , _parser = Just
    , _suggest = \_ -> return []
    , _examples = \_ -> return ["tests", "tests/Example.elm"]
    }



-- GUI (G1)


-- | for the overview of `ficus --help` only: main hands `gui` to GuiCmd before this parser
gui :: Terminal.Command
gui =
  let
    summary =
      "Ficus: desktop apps. `ficus gui run PAGE.html` opens a window on a page;\
      \ `ficus gui pack PAGE.html -o OUT` packs it into one executable."
  in
  Terminal.command "gui" (Common summary) "" P.empty noArgs noFlags (\() () -> GuiCmd.run (GuiCmd.parse []))



-- INSTALL


install :: Terminal.Command
install =
  let
    details =
      "The `install` command fetches packages from <https://package.elm-lang.org> for\
      \ use in your project:"

    example =
      stack
        [ reflow
            "For example, if you want to get packages for HTTP and JSON, you would say:"
        , P.indent 4 $ P.green $ P.vcat $
              [ "ficus install elm/http"
              , "ficus install elm/json"
              ]
        , reflow
            "Notice that you must say the AUTHOR name and PROJECT name! After running those\
            \ commands, you could say `import Http` or `import Json.Decode` in your code."
        , reflow
            "What if two projects use different versions of the same package? No problem!\
            \ Each project is independent, so there cannot be conflicts like that!"
        ]

    installArgs =
      oneOf
        [ require0 Install.NoArgs
        , require1 Install.Install package
        ]
  in
  Terminal.command "install" Uncommon details example installArgs noFlags Install.run



-- PUBLISH


publish :: Terminal.Command
publish =
  let
    details =
      "The `publish` command publishes your package on <https://package.elm-lang.org>\
      \ so that anyone in the Ficus community can use it."

    example =
      stack
        [ reflow
            "Think hard if you are ready to publish NEW packages though!"
        , reflow
            "Part of what makes Ficus great is the packages ecosystem. The fact that\
            \ there is usually one option (usually very well done) makes it way\
            \ easier to pick packages and become productive. So having a million\
            \ packages would be a failure in Elm. We do not need twenty of\
            \ everything, all coded in a single weekend."
        , reflow
            "So as community members gain wisdom through experience, we want\
            \ them to share that through thoughtful API design and excellent\
            \ documentation. It is more about sharing ideas and insights than\
            \ just sharing code! The first step may be asking for advice from\
            \ people you respect, or in community forums. The second step may\
            \ be using it at work to see if it is as nice as you think. Maybe\
            \ it ends up as an experiment on GitHub only. Point is, try to be\
            \ respectful of the community and package ecosystem!"
        , reflow
            "Check out <https://package.elm-lang.org/help/design-guidelines> for guidance on how to create great packages!"
        ]
  in
  Terminal.command "publish" Uncommon details example noArgs noFlags Publish.run



-- BUMP


bump :: Terminal.Command
bump =
  let
    details =
      "The `bump` command figures out the next version number based on API changes:"

    example =
      reflow
        "Say you just published version 1.0.0, but then decided to remove a function.\
        \ I will compare the published API to what you have locally, figure out that\
        \ it is a MAJOR change, and bump your version number to 2.0.0. I do this with\
        \ all packages, so there cannot be MAJOR changes hiding in PATCH releases in Ficus!"
  in
  Terminal.command "bump" Uncommon details example noArgs noFlags Bump.run



-- DIFF


diff :: Terminal.Command
diff =
  let
    details =
      "The `diff` command detects API changes:"

    example =
      stack
        [ reflow
            "For example, to see what changed in the HTML package between\
            \ versions 1.0.0 and 2.0.0, you can say:"
        , P.indent 4 $ P.green $ "ficus diff elm/html 1.0.0 2.0.0"
        , reflow
            "Sometimes a MAJOR change is not actually very big, so\
            \ this can help you plan your upgrade timelines."
        ]

    diffArgs =
      oneOf
        [ require0 Diff.CodeVsLatest
        , require1 Diff.CodeVsExactly version
        , require2 Diff.LocalInquiry version version
        , require3 Diff.GlobalInquiry package version version
        ]
  in
  Terminal.command "diff" Uncommon details example diffArgs noFlags Diff.run



-- HELPERS


stack :: [P.Doc] -> P.Doc
stack docs =
  P.vcat $ List.intersperse "" docs


reflow :: String -> P.Doc
reflow string =
  P.fillSep $ map P.text $ words string
