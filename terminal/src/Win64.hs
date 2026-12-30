module Win64
  ( targetParser
  , isWindows
  , Out(..)
  , hostTarget
  , outputProblem
  , noOutputProblem
  , exeName
  , precheck
  , compile
  , compileUnit
  , guiLink
  )
  where

-- WIN-A (docs/notes/WIN-A.md; GUI-W-DESIGN section 11, RW6 to RW8): `fmn make --target=win64` builds a Windows x86-64 program,
-- on Linux by cross-compiling. The generated C is the native one (runtime/fmn_win.h is inside it); this module holds what differs:
-- the output name (NAME.exe), the C compiler (--cc, else $FIRMIANA_CC, else mingw-w64 from PATH; it must target the UCRT), and the
-- link recipe (-static, -mwindows for a .gui, the hardening flags of GUI-W-DESIGN section 8, a manifest that sets the UTF-8
-- code page). WIN-D3: on Windows itself it is the target of every executable, with the compiler of WinHost. --target=win64-wasm is the other Windows .gui: the WebAssembly page packed onto gui-host.exe (GuiApp).

import qualified Control.Exception as E
import qualified System.Directory as Dir
import qualified System.Environment as Env
import qualified System.Exit as Exit
import qualified System.FilePath as FP
import qualified System.Info as Info
import qualified System.IO as IO
import qualified System.Process as Proc

import Terminal (Parser(..))

import qualified CcMessages
import qualified Native
import qualified NativeHarden
import qualified NativePopcnt
import qualified NativeSplit
import qualified Wasm
import qualified WinHost


-- | the parser of `make --target` (`fmn test` keeps Wasm.targetParser)
targetParser :: Parser Wasm.Target
targetParser =
  Parser
    { _singular = "target"
    , _plural = "targets"
    , _parser = \s ->
        case s of
          "win64" -> Just Wasm.TargetWin64
          "win64-wasm" -> Just Wasm.TargetWin64Wasm
          _ -> _parser Wasm.targetParser s
    , _suggest = \_ -> return ["wasm", "native", "win64", "win64-wasm"]
    , _examples = \_ -> return ["wasm", "native", "win64"]
    }


isWindows :: Maybe Wasm.Target -> Bool
isWindows target =
  target == Just Wasm.TargetWin64 || target == Just Wasm.TargetWin64Wasm



-- OUTPUT NAMES


-- | what --output asks for, as far as the Windows rules care
data Out
  = OutExe FilePath      -- an executable, .wasm or .mjs
  | OutGui FilePath
  | OutOther             -- .js, .html, .c and the dumps
  | OutNone              -- no --output
  | OutNull              -- /dev/null


-- | WIN-D3: on Windows an executable is a Windows program: without --target, and with --target=native, which is the same there
hostTarget :: Out -> Maybe Wasm.Target -> Maybe Wasm.Target
hostTarget out target =
  case out of
    OutExe name
      | WinHost.onWindows && FP.takeExtension name `elem` ["", ".exe"] && (target == Nothing || target == Just Wasm.TargetNative) ->
          Just Wasm.TargetWin64
    -- WIN-D4c: a desktop app too; an explicit --target is kept (--target=wasm is the WebAssembly page of the Linux host)
    OutGui _
      | WinHost.onWindows && target == Nothing -> Just Wasm.TargetWin64
    _ -> target


-- | Nothing when --target and --output go together, else the report
outputProblem :: Maybe Wasm.Target -> Out -> Maybe String
outputProblem target out =
  case (target, out) of
    (Just Wasm.TargetWin64Wasm, OutGui _) -> Nothing
    (Just Wasm.TargetWin64Wasm, _) ->
      Just ( "@@ WINDOWS WASM APP\n"
             ++ "--target=win64-wasm builds a Windows .gui app around the WebAssembly page, so it needs --output=NAME.gui:\n"
             ++ "\n"
             ++ "    fmn make src/Main.fmn --output=app.gui --target=win64-wasm\n"
             ++ "\n"
             ++ "For a Windows command line program use --target=win64." )
    (Just Wasm.TargetWin64, OutExe name)
      | FP.takeExtension name `elem` ["", ".exe"] -> Nothing
      | otherwise -> Just windowsOutput
    (Just Wasm.TargetWin64, OutOther) -> Just windowsOutput
    (_, OutExe name)
      | FP.takeExtension name == ".exe" && Info.os /= "mingw32" && not (isWindows target) ->
          Just ( "@@ WINDOWS OUTPUT\n"
                 ++ "The output name " ++ name ++ " ends in .exe, which is a Windows program. To build one, say so:\n"
                 ++ "\n"
                 ++ "    fmn make src/Main.fmn --output=" ++ name ++ " --target=win64" )
    _ -> Nothing
  where
    windowsOutput =
      "@@ WINDOWS OUTPUT\n"
      ++ "--target=win64 builds a Windows program, so the output is NAME or NAME.exe (a command line program) or NAME.gui\n"
      ++ "(a desktop app), for example\n"
      ++ "\n"
      ++ "    fmn make src/Main.fmn --output=main --target=win64"


-- | --target=win64 without --output, and main is not a Cli.program (whose default is NAME.exe)
noOutputProblem :: String
noOutputProblem =
  "@@ WINDOWS OUTPUT\n"
  ++ "main is not a Cli.program, so say what --target=win64 should build: a command line program or a desktop app:\n"
  ++ "\n"
  ++ "    fmn make src/Main.fmn --output=main --target=win64\n"
  ++ "    fmn make src/Main.fmn --output=app.gui --target=win64"


-- | the Windows file of an output name: NAME, NAME.exe and NAME.gui all give NAME.exe
exeName :: FilePath -> FilePath
exeName name =
  case FP.takeExtension name of
    ".exe" -> name
    ".gui" -> FP.replaceExtension name "exe"
    _ -> name ++ ".exe"



-- THE C COMPILER


data Cc =
  Cc
    { _prog :: String
    , _more :: [String]
    }


-- | the compiler: --cc, else $FIRMIANA_CC (either one is then the only candidate), else the first from PATH. It must be a
-- mingw-w64 compiler for x86-64 that uses the UCRT. Left = the report.
-- WIN-D3: on Windows $CC comes after $FIRMIANA_CC, then llvm-mingw beside fmn.exe, then PATH; _prog is then the full path of the file
resolve :: Maybe String -> IO (Either String Cc)
resolve flag =
  do  env <- Env.lookupEnv "FIRMIANA_CC"
      cc <- if WinHost.onWindows then Env.lookupEnv "CC" else return Nothing
      flagWords <- traverse WinHost.commandWords flag
      envWords <- traverse WinHost.commandWords env
      ccWords <- traverse WinHost.commandWords cc
      case (flagWords, envWords, ccWords) of
        (Just (p : more), _, _) -> explicit "--cc" (Cc p more)
        (_, Just (p : more), _) -> explicit "FIRMIANA_CC" (Cc p more)
        (_, _, Just (p : more)) -> explicit "CC" (Cc p more)
        _ | WinHost.onWindows -> beside
          | otherwise -> fromPath candidates
  where
    candidates = "x86_64-w64-mingw32-clang" : (if WinHost.onWindows then ["clang", "gcc"] else [])
    explicit from cc =
      do  found <- Native.findProg (_prog cc)
          ok <- maybe (return False) (\file -> targetsUcrt (at file cc)) found
          case found of
            Just file | ok -> return (Right (at file cc))
            _ ->
              Left <$> noCompiler ("`" ++ unwords (_prog cc : _more cc) ++ "` (from " ++ from ++ ") "
                                    ++ (maybe "cannot be found" (\_ -> "does not build them") found))
    beside =
      do  dir <- WinHost.besideDir
          there <- Dir.doesDirectoryExist dir
          if not there then fromPath candidates else
            do  found <- Native.findProg (WinHost.besideCompiler dir)
                ok <- maybe (return False) (\file -> targetsUcrt (Cc file [])) found
                case found of
                  Just file | ok -> return (Right (Cc file []))
                  Just file -> Left <$> noCompiler (file ++ " does not build them")
                  Nothing -> Left <$> noCompiler ("the folder " ++ dir ++ " has no bin\\x86_64-w64-mingw32-clang.exe in it")
    fromPath names =
      case names of
        [] ->
          do  found <- mapM Native.findProg candidates
              Left <$> noCompiler (
                case [ name | (name, Just _) <- zip candidates found ] of
                  [] -> "I found none: there is no " ++ orList candidates ++ " on PATH"
                  there -> "none on PATH builds them (I tried " ++ unwords there ++ ")")
        name : rest ->
          do  found <- Native.findProg name
              ok <- maybe (return False) (\file -> targetsUcrt (at file (Cc name []))) found
              case found of
                Just file | ok -> return (Right (at file (Cc name [])))
                _ -> fromPath rest
    at file cc = if WinHost.onWindows then cc { _prog = file } else cc
    orList names =
      case names of
        [one] -> one
        _ -> foldr1 (\a b -> a ++ ", " ++ b) (init names) ++ " or " ++ last names


-- | the compiler, when it can take these arguments (WinHost.batchProblem)
resolveFor :: Maybe String -> [String] -> IO (Either String Cc)
resolveFor flag args =
  do  resolved <- resolve flag
      return $
        case resolved of
          Right cc -> maybe resolved Left (WinHost.batchProblem (_prog cc) (_more cc ++ args))
          Left _ -> resolved


-- | preprocess a few lines: the compiler must say that it is mingw-w64 for x86-64 with the UCRT
targetsUcrt :: Cc -> IO Bool
targetsUcrt cc =
  do  result <- E.try (Proc.readProcessWithExitCode (_prog cc) (_more cc ++ ["-E", "-x", "c", "-"]) source)
      return $
        case result of
          Right (Exit.ExitSuccess, _, _) -> True
          Right _ -> False
          Left e -> let _ = e :: E.IOException in False
  where
    source =
      unlines
        [ "#include <stdio.h>"
        , "#if !defined(__MINGW64__) || !defined(__x86_64__)"
        , "#error not mingw-w64 for x86-64"
        , "#endif"
        , "#if !defined(_UCRT)"
        , "#error not the Universal CRT"
        , "#endif"
        ]


noCompiler :: String -> IO String
noCompiler why =
  if WinHost.onWindows then (\dir -> WinHost.noCompiler dir why) <$> WinHost.besideDir else return (noCrossCompiler why)


noCrossCompiler :: String -> String
noCrossCompiler why =
  "@@ NO WINDOWS C COMPILER\n"
  ++ "--target=win64 needs a C compiler for 64-bit Windows that uses the Universal CRT (UCRT), and " ++ why ++ ".\n"
  ++ "\n"
  ++ "Get llvm-mingw 20261202, the ucrt archive for your system, from\n"
  ++ "\n"
  ++ "    https://github.com/mstorsjo/llvm-mingw/releases/tag/20261202\n"
  ++ "\n"
  ++ "unpack it, and put its bin directory on PATH, or name the compiler with --cc (or in FIRMIANA_CC):\n"
  ++ "\n"
  ++ "    --cc=DIR/bin/x86_64-w64-mingw32-clang"


-- | Nothing when there is a compiler, else the report
precheck :: Maybe String -> IO (Maybe String)
precheck flag =
  either Just (const Nothing) <$> resolve flag



-- HARDENING AND THE MANIFEST


-- | GUI-W-DESIGN section 8 (M3): the flags the compiler takes; a refused one (gcc has no -mguard=cf) is left out
harden :: Cc -> FilePath -> IO NativeHarden.Harden
harden cc scratch =
  do  Dir.createDirectoryIfMissing True scratch
      let src = scratch FP.</> "firmiana-win-probe.c"
          exe = scratch FP.</> "firmiana-win-probe.exe"
          try args =
            do  result <- E.try (Proc.readProcessWithExitCode (_prog cc)
                                   (_more cc ++ ["-std=c99", "-O2", "-Werror"] ++ args ++ [src, "-o", exe, "-static"]) "")
                return $
                  case result of
                    Right (Exit.ExitSuccess, _, _) -> True
                    Right _ -> False
                    Left e -> let _ = e :: E.IOException in False
          both = [["-fstack-protector-strong"], ["-mguard=cf"]]
          linkOnly = [["-Wl,--dynamicbase"], ["-Wl,--high-entropy-va"], ["-Wl,--nxcompat"]]
          groups = both ++ linkOnly
      writeFile src "#include <string.h>\nint main(int argc, char **argv) { char b[64]; strncpy(b, argv[0], 63); return b[argc & 63] == 1; }\n"
      allOk <- try (concat groups)
      taken <- if allOk then return groups else
                 do  oks <- mapM try groups
                     return [ g | (g, True) <- zip groups oks ]
      mapM_ (\f -> E.try (Dir.removeFile f) :: IO (Either E.IOException ())) [src, exe]
      let compileFlags = concat [ g | g <- both, g `elem` taken ]
      return (NativeHarden.Harden compileFlags (compileFlags ++ concat [ g | g <- linkOnly, g `elem` taken ])
                (concat [ g | g <- groups, g `notElem` taken ]))


-- | the manifest of a Windows program, compiled by windres to the object `base`.res.o. It sets the process code page to UTF-8
-- (paths of fopen and friends). A .gui also gets what the GUI host's window needs (gui-host src/w32/fmngui.manifest)
manifestObject :: Cc -> Bool -> FilePath -> IO (Either String FilePath)
manifestObject cc gui base =
  do  let rc = base FP.<.> "rc"
          object = base FP.<.> "res.o"
      Dir.createDirectoryIfMissing True (FP.takeDirectory base)
      writeFile rc (manifestResource (manifestText gui))
      found <- findWindres cc
      case found of
        Nothing ->
          return $ Left $
            "@@ NO WINDRES\n"
            ++ "A Windows program carries a manifest, compiled by windres, but I find no windres beside " ++ _prog cc ++ "\n"
            ++ "or on PATH. llvm-mingw and mingw-w64's binutils both have it."
        Just windres ->
          do  absObject <- Dir.makeAbsolute object
              let args = ["-F", "pe-x86-64", "-O", "coff", rc, absObject]
              result <- E.try (Proc.readProcessWithExitCode windres args "")
              return $
                case result of
                  Right (Exit.ExitSuccess, _, _) -> Right object
                  Right (_, _, err) -> Left (failed windres args err)
                  Left e -> Left (failed windres args (show (e :: E.IOException)))
  where
    failed windres args err =
      "@@ MANIFEST FAILED\n" ++ unwords (windres : args) ++ "\n\n" ++ err


-- | the windres of the compiler: its name with -windres for -clang or -gcc, else llvm-windres or windres beside it or on PATH
findWindres :: Cc -> IO (Maybe FilePath)
findWindres cc =
  do  compiler <- Native.findProg (_prog cc)
      let name = FP.takeFileName (maybe (_prog cc) id compiler)
          beside = maybe "" FP.takeDirectory compiler
          stem = if FP.takeExtension name == ".exe" then FP.dropExtension name else name
          prefixed = [ reverse (drop (length suffix) (reverse stem)) ++ "-windres"
                     | suffix <- ["-clang", "-gcc"], reverse suffix == take (length suffix) (reverse stem) ]
          here = if null beside then [] else map (beside FP.</>) (prefixed ++ ["llvm-windres", "windres"])
          names = prefixed ++ ["x86_64-w64-mingw32-windres", "llvm-windres", "windres"]
      dir <- if WinHost.onWindows then (\d -> [ d FP.</> "bin" FP.</> "llvm-windres" ]) <$> WinHost.besideDir else return []     -- for a .bat elsewhere
      first (here ++ dir ++ names)
  where
    first names =
      case names of
        [] -> return Nothing
        name : rest ->
          do  found <- findExe name
              maybe (first rest) (return . Just) found
    findExe name =
      do  found <- Native.findProg name
          case found of
            Nothing | FP.takeFileName name /= name -> Native.findProg (name ++ ".exe")
            _ -> return found


-- | the resource script that holds the manifest's text itself (type 24, RT_MANIFEST), so that windres reads no second file and
-- needs no working directory. The object is byte for byte that of `1 24 "FILE"`
manifestResource :: String -> String
manifestResource text =
  "1 24\nBEGIN\n" ++ concatMap row (lines text) ++ "END\n"
  where
    row line = "  \"" ++ concatMap (\c -> if c == '"' then "\"\"" else [c]) line ++ "\\n\"\n"


manifestText :: Bool -> String
manifestText gui =
  unlines $
    [ "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?>"
    , "<assembly xmlns=\"urn:schemas-microsoft-com:asm.v1\" manifestVersion=\"1.0\">"
    , "  <trustInfo xmlns=\"urn:schemas-microsoft-com:asm.v3\">"
    , "    <security><requestedPrivileges><requestedExecutionLevel level=\"asInvoker\" uiAccess=\"false\"/></requestedPrivileges></security>"
    , "  </trustInfo>"
    , "  <compatibility xmlns=\"urn:schemas-microsoft-com:compatibility.v1\">"
    , "    <application><supportedOS Id=\"{8e0f7a12-bfb3-4fe8-b9a5-48fd50a15a9a}\"/></application>"
    , "  </compatibility>"
    , "  <application xmlns=\"urn:schemas-microsoft-com:asm.v3\">"
    , "    <windowsSettings>"
    , "      <activeCodePage xmlns=\"http://schemas.microsoft.com/SMI/2019/WindowsSettings\">UTF-8</activeCodePage>"
    , "      <longPathAware xmlns=\"http://schemas.microsoft.com/SMI/2016/WindowsSettings\">true</longPathAware>"
    ]
    ++ [ "      <dpiAware xmlns=\"http://schemas.microsoft.com/SMI/2005/WindowsSettings\">true/pm</dpiAware>" | gui ]
    ++ [ "      <dpiAwareness xmlns=\"http://schemas.microsoft.com/SMI/2016/WindowsSettings\">PerMonitorV2</dpiAwareness>" | gui ]
    ++
    [ "    </windowsSettings>"
    , "  </application>"
    ]
    ++
    (if not gui then [] else
      [ "  <dependency>"
      , "    <dependentAssembly>"
      , "      <assemblyIdentity type=\"win32\" name=\"Microsoft.Windows.Common-Controls\" version=\"6.0.0.0\" processorArchitecture=\"*\""
      , "                        publicKeyToken=\"6595b64144ccf1df\" language=\"*\"/>"
      , "    </dependentAssembly>"
      , "  </dependency>"
      ])
    ++ [ "</assembly>" ]



-- COMPILE


-- | the C of `cFile` to the Windows executable `exe`, as Native.compile does for the host
-- (CS-2: `parts` as there)
compile :: Maybe String -> Bool -> [FilePath] -> FilePath -> FilePath -> [FilePath] -> [String] -> IO (Either String ())
compile flag debug parts cFile exe objects linkFlags =
  do  made <- compileTo flag debug parts cFile exe objects linkFlags
      return (either (Left . (++ WinHost.percentNote [cFile, exe])) Right made)


compileTo :: Maybe String -> Bool -> [FilePath] -> FilePath -> FilePath -> [FilePath] -> [String] -> IO (Either String ())
compileTo flag debug parts cFile exe objects linkFlags =
  do  resolved <- resolveFor flag (cFile : exe : objects ++ linkFlags)
      case resolved of
        Left problem -> return (Left problem)
        Right cc ->
          do  h <- harden cc (FP.takeDirectory cFile)
              case NativeHarden._skipped h of
                [] -> return ()
                skipped -> IO.hFlush IO.stdout >> IO.hPutStrLn IO.stderr ("Note: the C compiler does not take " ++ unwords skipped ++ ", so the program is built without it.")
              made <- manifestObject cc False (FP.dropExtension cFile)
              case made of
                Left problem -> return (Left problem)
                Right resource ->
                  do  popcnt <- NativePopcnt.flags (_prog cc) (_more cc) (cFile ++ ".popcnt.c")      -- RT-PERF1
                      flags <- Native.buildFlags debug
                      let first = _more cc ++ flags ++ popcnt ++ NativeHarden._compile h
                          title = "@@ C COMPILER FAILED"
                          why = "The C compiler failed on the generated C, so there is no executable " ++ exe ++ ".\n"
                                ++ "\n"
                                ++ "This is probably a bug in Firmiana."
                      compiled <- if null parts then return (Right [cFile]) else NativeSplit.compileParts (_prog cc) first parts
                      let files = either (const []) id compiled
                          args = first ++ files ++ objects ++ [resource, "-o", exe]
                                 ++ linkFlags ++ ["-lm", "-static"] ++ systemLibs ++ NativeHarden._link h
                      Dir.createDirectoryIfMissing True (FP.takeDirectory exe)
                      case compiled of
                        Left (NativeSplit.NoCompiler e) -> return (Left (failure cc first title why (show e)))
                        Left (NativeSplit.Failed n partArgs) -> return (Left (failure cc partArgs title why ("Exit code " ++ show n)))
                        Right _ ->
                          do  linked <- run cc args title why
                              if null parts then return () else NativeSplit.removeObjects files
                              return linked


-- | a shim of the "c-ffi" settings (NativeFfi), as Native.compileUnit
compileUnit :: Maybe String -> FilePath -> FilePath -> Maybe FilePath -> [String] -> IO (Either String ())
compileUnit flag scratch exe messages args0 =      -- scratch: the directory of the program's C, for the probe's files
  do  resolved <- resolveFor flag (scratch : args0)
      case resolved of
        Left problem -> return (Left problem)
        Right cc ->
          do  h <- harden cc scratch
              runTo messages cc (_more cc ++ NativeHarden._compile h ++ args0) "@@ C SHIM FAILED"
                ("The C compiler failed on a C source of the \"c-ffi\" settings, so there is no executable " ++ exe ++ ".")


-- | what HostReactor.compile needs to link a native .gui for Windows: the compiler's words (its --cc) and the flags. The
-- manifest and -mwindows go to the link
guiLink :: Maybe String -> FilePath -> IO (Either String (String, NativeHarden.Harden))
guiLink flag cFile =
  do  resolved <- resolve flag
      case resolved of
        Left problem -> return (Left problem)
        Right cc ->
          do  h <- harden cc (FP.takeDirectory cFile)
              made <- manifestObject cc True (FP.dropExtension cFile)
              return $
                case made of
                  Left problem -> Left problem
                  Right resource ->
                    Right ( unwords (_prog cc : _more cc)
                          , h { NativeHarden._link = [resource, "-static", "-mwindows"] ++ systemLibs ++ NativeHarden._link h } )

-- WIN-B: winpthreads (the workers of Concurrent, extern tasks, threads of shims) and Winsock (the loop's wait), both after the objects
-- and libraries that use them; a program that uses neither imports nothing more
systemLibs :: [String]
systemLibs = ["-lwinpthread", "-lws2_32"]



run :: Cc -> [String] -> String -> String -> IO (Either String ())
run =
  runTo Nothing


-- | FFI-CHECK: `messages`: the file for those of the C compiler, else they go to the terminal
runTo :: Maybe FilePath -> Cc -> [String] -> String -> String -> IO (Either String ())
runTo messages cc args title why =
  do  result <- E.try (CcMessages.run messages (_prog cc) args)
      return $
        case result of
          Right Exit.ExitSuccess -> Right ()
          Right (Exit.ExitFailure n) -> Left (failure cc args title why ("Exit code " ++ show n))
          Left e -> Left (failure cc args title why (show (e :: E.IOException)))


failure :: Cc -> [String] -> String -> String -> String -> String
failure cc args title why how =
      title ++ "\n" ++ why ++ "\n\n" ++ how ++ " of:\n\n    " ++ unwords (_prog cc : args)
