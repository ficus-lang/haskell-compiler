# WIN-FIX1: the Windows console Ctrl+C race, ::1 in the Host, kit WIN-FIX1, the repl banner

Branch fix/win1 from ficus e1eb9dce, 2026-12-20. From the real Windows 11 results of kit WIN-GIT-671fd505 (two runs).

## Causes

1. **The kit's Ctrl+C was never a Ctrl+C on a real Windows (verified in conhost's source, microsoft/terminal main).** wincon.exe typed
   Ctrl+C as key events with WriteConsoleInputW. Those reach InputBuffer::_WriteBuffer (src/host/inputBuffer.cpp), which knows only
   Ctrl+S; the cooked read takes 0x03 as a character of the line (echoed ^C). Only a key from the window or a terminal goes through
   HandleGenericKeyEvent (src/host/input.cpp): CTRL_C_EVENT, and the waiting cooked read is ended with no characters and its line dropped.
   So console-2, 3 and 4 waited. Run 1's C000013A codes were the windows closed by hand (the user's note), not fmn.exe ended by Ctrl+C.
   Run 2's "40 +" line and the later steps out of step are explained by the ^C left in the line and keys pressed by hand (unverified).
   Under Wine the console makes a signal of the key while a read waits, which is why Wine passed.
2. **fmn.exe had a Ctrl+C handler only while a read waited** (t5_repl_win.h of WIN-D4b-4). Before the first read and between the end of
   an evaluation's child and the next read, the default handler ends the program (0xC000013A). conhost sends CTRL_C_EVENT to the programs
   of the console one after the other after its lock is given back (ProcessCtrlEvents), so the parent's can come after the child has
   ended and delegate_ctlc's handler is gone: a real race, seen as an ending after <cancelled> (unverified on a real Windows: the kit could
   not produce a real Ctrl+C). A late signal could also cancel the next read, which loses the line typed into it.
3. **421 for Invoke-WebRequest http://[::1]:P/**: Rules.hostAllowed took the text [::1] only. Edge sends [::1]:P (the user checked);
   Windows PowerShell's .NET Framework sends another form, most likely [0:0:0:0:0:0:0:1]:P (the old Uri canonical form; unverified:
   reactor.ps1 now records the Host line it sends, and a 421 names the Host the reactor got).

## Changes

- t5_repl_winctl.h: one handler from withReader (t5_repl_begin) to the end of the program; Ctrl+C never ends the session, Ctrl+Break and
  closing do. A Ctrl+C up to 1.5 s after a child of delegate_ctlc ended is that child's; one whose read conhost ended (no characters) is
  that read's (owed for 3 s); otherwise it is counted and ends only the read that waited when it came. The line state is reset at 'I'.
- Develop.LoopbackHost (translated): ::1 in every form inside [ ]: compressed or full, leading zeros, any case, an IPv4 tail, a zone
  after %; not ::ffff:127.0.0.1, not ::. Unit cases: firmiana-tests/t5/kernels/KernelLoopback.hs (pilot of step t5; WRONG fails), the Host
  table of reactorcmds.py (both compilers). The 421 text adds "The request named: HOST" (printable ASCII, at most 200 characters).
- Kit: wincon.exe pty mode (winconpty.h, a pseudoconsole: Ctrl+C as a keyboard's), chosen by kit4.exe on a real Windows; key mode under
  Wine (Wine's pseudoconsole gives no signal for 0x03 and ends the program). WINE lines of the scripts stay, done under Wine only. Cases
  host|.. on ::1; cache4|readonly (read-only d.dat in a writable folder: exit 0, replaced and writable, no report; decided 13 Dec, WIN-C's
  rename unchanged) and cache4|folder (icacls /deny (W) on elm-stuff\0.19.3-firmiana: exit 1, PERMISSION DENIED naming d.dat; the deny is
  always taken away; skipped under Wine, which has no ACLs).
- Repl banner: "Firmiana 0.1.0-dev" (Firmiana.Dist.firmianaVersion), no link (docs/guide has no section on the repl). replcmds' part elm checks
  the banner of both compilers and compares with elm0193 after it.

## Texts that still name Elm or its version (not changed)

Links built from the Elm version: compiler/src/Reporting/Doc.hs:189 makeLink and :194 makeNakedLink (https://elm-lang.org/0.19.3/PAGE),
used at terminal/src/Repl.hs:553 (:help "More info at"), terminal/src/Init.hs:55, builder/src/Reporting/Exit.hs:134 and :1986,
compiler/src/Generate/JavaScript.hs:95, :100, :394 (in the JavaScript), and through fancyLink/reflowLink at: compiler/src/Reporting/Error/Syntax.hs:884 compiler/src/Reporting/Error/Syntax.hs:911 compiler/src/Reporting/Error/Syntax.hs:1185 compiler/src/Reporting/Error/Canonicalize.hs:1032 compiler/src/Reporting/Error/Type.hs:764 compiler/src/Reporting/Error/Type.hs:912 compiler/src/Reporting/Error/Type.hs:923 compiler/src/Reporting/Error/Type.hs:957 compiler/src/Reporting/Error/Type.hs:1007 compiler/src/Reporting/Error/Type.hs:2048 
`fmn --version` prints 0.19.3 on purpose (Commands.hs:358-360). Reactor: reactor/src/Index.elm:279 (package links to
package.elm-lang.org); its pages otherwise name no Elm. The lines below are found by grep (strings with Elm, elm-lang.org or 0.19.3):

### help, version, init (10)

- terminal/src/Main.hs:87 `"The 'publish' command publishes your package on <https://package.elm-lang.org>\`
- terminal/src/Main.hs:110 `"Check out <https://package.elm-lang.org/help/design-guidelines> for guidance on how to create great packages!`
- terminal/src/Commands.hs:68 `, P.black "I highly recommend working through <https://guide.elm-lang.org> to get started."`
- terminal/src/Commands.hs:78 `\ based on Elm 0.19.3, so the Elm guide and the Elm community are good places to learn."`
- terminal/src/Commands.hs:250 `"The 'install' command fetches packages from <https://package.elm-lang.org> for\`
- terminal/src/Commands.hs:358 `summary = "Show the Firmiana version, commit and date. ('--version' prints 0.19.3, as Elm does.)"`
- terminal/src/Commands.hs:360 `example = reflow "'fmn --version' prints 0.19.3 on purpose, so tools that parse Elm's version keep working."`
- terminal/src/Commands.hs:381 `"Start working through <https://guide.elm-lang.org> to learn how to use this!\`
- terminal/src/Init.hs:47 `,"Elm","projects","always","start","with","an",D.green "elm.json","file."`
- terminal/src/Init.hs:51 `"Now you may be wondering, what will be in this file? How do I add Elm files to\`

### other commands (3)

- terminal/src/Make.hs:274 `++ "--debug adds the Elm Debugger, which exists only for JavaScript and HTML output (--output=NAME.js or NAME.`
- terminal/src/Playground/Rules.hs:497 `, " \"elm-version\": \"0.19.3\","`
- terminal/src/GuiApp.hs:364 `++ "--debug adds the Elm Debugger, which a .gui app (" ++ out ++ ") does not have. Remove --debug, or debug th`

### make and package messages (builder) (45)

- builder/src/Firmiana/GitProblem.hs:112 `(Pkg.toChars pkg ++ " is a package of Elm's site, and I install those without a version.")`
- builder/src/Firmiana/GitProblem.hs:125 `[ D.reflow "Packages from git, versions given to 'install', and --update, --offline and --locked are Firmiana thi`
- builder/src/Firmiana/GitProblem.hs:131 `(Pkg.toChars pkg ++ " is a package of Elm's, so I will not take it from a git repository.")`
- builder/src/Firmiana/GitProblem.hs:132 `[ D.reflow "The packages on Elm's site, those of the kit that comes with fmn, and all by the authors elm and`
- builder/src/Firmiana/GitProblem.hs:149 `("I will not take " ++ Pkg.toChars pkg ++ " from git: I cannot check that it is not a package of Elm's site.")`
- builder/src/Firmiana/GitProblem.hs:150 `[ D.reflow "There is no cached list of Elm's packages, and with --offline (or without a network) I cannot fetc`
- builder/src/Reporting/Exit.hs:124 `\ forums at https://elm-lang.org/community for help!"`
- builder/src/Reporting/Exit.hs:205 `, "But check <https://package.elm-lang.org> to see all possibilities!"`
- builder/src/Reporting/Exit.hs:268 `"Elm packages always have an elm.json that says current the version number. If\`
- builder/src/Reporting/Exit.hs:279 `\ on <https://package.elm-lang.org> and therefore has no version to bump!"`
- builder/src/Reporting/Exit.hs:287 `,"but","I","cannot","find","that","version","on","<https://package.elm-lang.org>."`
- builder/src/Reporting/Exit.hs:393 `"Elm packages always have an elm.json that states the version number,\`
- builder/src/Reporting/Exit.hs:412 `"I cannot publish this package: it is a Firmiana package, and Firmiana packages cannot go to Elm's package site."`
- builder/src/Reporting/Exit.hs:415 `"Nothing was sent. A package of Elm code only publishes as before. There is no package site for\`
- builder/src/Reporting/Exit.hs:429 `,"the","initial","version","for","all","Elm","packages."`
- builder/src/Reporting/Exit.hs:463 `,"From","there,","have","Elm","bump","the","version","by","running:"`
- builder/src/Reporting/Exit.hs:467 `"If you want more insight on the API changes Elm detects, you\`
- builder/src/Reporting/Exit.hs:535 `"By publishing a package you are inviting the Elm community to build\`
- builder/src/Reporting/Exit.hs:801 `,"again","and","again?","Instead,","Elm","caches","packages","in"`
- builder/src/Reporting/Exit.hs:804 `,"Elm","projects","check","that","cache","before","trying","the","internet."`
- builder/src/Reporting/Exit.hs:845 `"I was not able to connect to https://package.elm-lang.org/ though, so I was only\`
- builder/src/Reporting/Exit.hs:877 `"I was not able to connect to https://package.elm-lang.org/ though, so I was only\`
- builder/src/Reporting/Exit.hs:893 `"I looked through https://package.elm-lang.org for packages with similar names\`
- builder/src/Reporting/Exit.hs:906 `"I could not connect to https://package.elm-lang.org though, so new packages may\`
- builder/src/Reporting/Exit.hs:1072 `"A project has one of them: elm.json for a project that Elm can build too (Firmiana\`
- builder/src/Reporting/Exit.hs:1073 `\ settings go in its \"firmiana\" object, which Elm ignores), or firmiana.json for a\`
- builder/src/Reporting/Exit.hs:1199 `["Elm","checks","that","all","package","APIs","follow","semantic","versioning,"`
- builder/src/Reporting/Exit.hs:1214 `,"instead?","Elm","checks","that","all","package","APIs","follow","semantic"`
- builder/src/Reporting/Exit.hs:1280 `["Elm","packages","generally","use"`
- builder/src/Reporting/Exit.hs:1359 `"I could not connect to https://package.elm-lang.org to get the latest list of\`
- builder/src/Reporting/Exit.hs:1376 `"Your elm.json says this package needs a version of Elm in this range:"`
- builder/src/Reporting/Exit.hs:1379 `[ "But", "you", "are", "using", "Elm"`
- builder/src/Reporting/Exit.hs:1387 `"Your elm.json says this application needs a different version of Elm."`
- builder/src/Reporting/Exit.hs:1427 `"If that does not work, go to https://elm-lang.org/community and ask for\`
- builder/src/Reporting/Exit.hs:1561 `\ on Elm slack can probably help as well."`
- builder/src/Reporting/Exit.hs:1718 `"It looks like you are starting a new Elm project. Very exciting! Try running:"`
- builder/src/Reporting/Exit.hs:1748 `"I recommend reading through https://guide.elm-lang.org for guidance on what to\`
- builder/src/Reporting/Exit.hs:1778 `,"multiple","Elm","nodes.","The","generated","JavaScript","also","shares"`
- builder/src/Reporting/Exit.hs:1814 `\ way Elm." ++ Module.toChars m ++ ".init() is definitely defined in the\`
- builder/src/Reporting/Exit.hs:1830 `"Or use https://package.elm-lang.org/packages/elm/core/latest/Platform#worker to\`
- builder/src/Reporting/Exit.hs:1838 `\ That way functions like Elm." ++ Module.toChars m ++ ".init() are\`
- builder/src/Reporting/Exit.hs:1855 `"Or use https://package.elm-lang.org/packages/elm/core/latest/Platform#worker to\`
- builder/src/Reporting/Exit.hs:1913 `"I can only compile Elm files (with a .elm extension) or Firmiana files (with a .fmn extension) but you want me t`
- builder/src/Elm/Details.hs:653 `do let path = src </> Module.toFilePath name <.> "elm"`
- builder/src/Elm/Details.hs:688 `do let path = dir </> Module.toFilePath name <.> "elm"`

### compiler error texts (Elm's, kept for byte-equal reports) (60)

- compiler/src/Reporting/Doc.hs:189 `"<https://elm-lang.org/" <> V.toChars V.compiler <> "/" <> fileName <> ">"`
- compiler/src/Reporting/Doc.hs:194 `"https://elm-lang.org/" <> V.toChars V.compiler <> "/" <> fileName`
- compiler/src/Reporting/Error/Json.hs:224 `\ of JSON value is not needed for any of the uses that Elm has for now."`
- compiler/src/Reporting/Error/Main.hs:100 `\ side-effects and runtime exceptions into Elm!"`
- compiler/src/Reporting/Error/Main.hs:110 `\ unexpected data cannot sneak in and crash the Elm program."`
- compiler/src/Reporting/Error/Derive.hs:267 `"decode" -> D.toSimpleHint "The derived decoder is named 'decoder', as the decoders of Elm programs usually ar`
- compiler/src/Reporting/Error/Docs.hs:80 `"Learn more at <https://package.elm-lang.org/help/documentation-format>"`
- compiler/src/Reporting/Error/Docs.hs:127 `"Read through <https://package.elm-lang.org/help/documentation-format> for\`
- compiler/src/Reporting/Error/Syntax.hs:844 `"I am not sure what is going on, but I recommend starting an Elm\`
- compiler/src/Reporting/Error/Syntax.hs:854 `\ examples at <https://elm-lang.org/examples> for more help getting started!"`
- compiler/src/Reporting/Error/Syntax.hs:1073 `\ more sense as you work through <https://guide.elm-lang.org> though!"`
- compiler/src/Reporting/Error/Syntax.hs:1104 `"It is not used for anything in Elm syntax. It is used for multi-line strings in\`
- compiler/src/Reporting/Error/Syntax.hs:1106 `\ can use Elm's multi-line string syntax like this:"`
- compiler/src/Reporting/Error/Syntax.hs:1130 `"It is not used for anything in Elm syntax. Are you coming from a language where\`
- compiler/src/Reporting/Error/Syntax.hs:1143 `"It is not used for anything in Elm syntax. Try removing it?"`
- compiler/src/Reporting/Error/Syntax.hs:1436 `"I ran into a tab, but tabs are not allowed in Elm files."`
- compiler/src/Reporting/Error/Syntax.hs:1450 `"Elm files use UTF-8 character encoding, but I ran into something outside of that format:"`
- compiler/src/Reporting/Error/Syntax.hs:1469 `"Multi-line comments can be nested in Elm, so {- {- -} -} is a comment\`
- compiler/src/Reporting/Error/Syntax.hs:2416 `,"is","reserved","in","Elm,","so","it","cannot"`
- compiler/src/Reporting/Error/Syntax.hs:2433 `"The '" ++ keyword ++ "' keyword has a special meaning in Elm, so it can only be used in certain situations."`
- compiler/src/Reporting/Error/Syntax.hs:2853 `"Elm files use UTF-8 character encoding, but I ran into something outside of that format:"`
- compiler/src/Reporting/Error/Syntax.hs:2920 `"Elm files use UTF-8 character encoding, but I ran into something outside of that format:"`
- compiler/src/Reporting/Error/Syntax.hs:2958 `"Elm uses double quotes for strings like \"hello\", whereas it uses single\`
- compiler/src/Reporting/Error/Syntax.hs:2981 `"Elm files use UTF-8 character encoding, but I ran into something outside of that format:"`
- compiler/src/Reporting/Error/Syntax.hs:3633 `,"is","reserved","in","Elm,","so","it","cannot"`
- compiler/src/Reporting/Error/Syntax.hs:3650 `"The '" ++ keyword ++ "' keyword has a special meaning in Elm, so it can only be used in certain situations."`
- compiler/src/Reporting/Error/Syntax.hs:4597 `\ This is the stylistic convention in the Elm ecosystem."`
- compiler/src/Reporting/Error/Syntax.hs:4615 `\ This is the stylistic convention in the Elm ecosystem!"`
- compiler/src/Reporting/Error/Syntax.hs:4832 `\ This is the stylistic convention in the Elm ecosystem."`
- compiler/src/Reporting/Error/Syntax.hs:4892 `\ This is the stylistic convention in the Elm ecosystem."`
- compiler/src/Reporting/Error/Syntax.hs:4923 `\ This is the stylistic convention in the Elm ecosystem."`
- compiler/src/Reporting/Error/Syntax.hs:4951 `\ This is the stylistic convention in the Elm ecosystem."`
- compiler/src/Reporting/Error/Syntax.hs:6047 `\ This is the stylistic convention in the Elm ecosystem."`
- compiler/src/Reporting/Error/Syntax.hs:6065 `\ This is the stylistic convention in the Elm ecosystem."`
- compiler/src/Reporting/Error/Canonicalize.hs:379 `"Elm does not have a (===) operator like JavaScript."`
- compiler/src/Reporting/Error/Canonicalize.hs:389 `"Elm uses a different name for the “not equal” operator:"`
- compiler/src/Reporting/Error/Canonicalize.hs:415 `"Elm does not use (%) as the remainder operator:"`
- compiler/src/Reporting/Error/Canonicalize.hs:420 `\ <https://package.elm-lang.org/packages/elm/core/latest/Basics#remainderBy>"`
- compiler/src/Reporting/Error/Canonicalize.hs:423 `\ <https://package.elm-lang.org/packages/elm/core/latest/Basics#modBy>"`
- compiler/src/Reporting/Error/Canonicalize.hs:518 `\ incorrect results because Elm optimizations assume there are no side-effects."`
- compiler/src/Reporting/Error/Canonicalize.hs:529 `\ unexpected data cannot sneak in and crash the Elm program."`
- compiler/src/Reporting/Error/Canonicalize.hs:537 `[ D.reflow $ "I cannot handle that. The types that CAN flow in and out of Elm include:"`
- compiler/src/Reporting/Error/Canonicalize.hs:596 `\ anything particular back to Elm."`
- compiler/src/Reporting/Error/Canonicalize.hs:657 `"Elm does not have mutation, so when I see " ++ Members.displayName name`
- compiler/src/Reporting/Error/Canonicalize.hs:703 `"Elm does not have mutation, so when I see " ++ Members.displayName name`
- compiler/src/Reporting/Error/Canonicalize.hs:750 `"Linters advise against shadowing, so Elm makes “best practices” the default. Read"`
- compiler/src/Reporting/Error/Canonicalize.hs:768 `"for more comprehensive advice on working with large chunks of data in Elm."`
- compiler/src/Reporting/Error/Canonicalize.hs:1176 `, D.link "Hint" "Read" "imports" "to see how 'import' declarations work in Elm."`
- compiler/src/Reporting/Error/Canonicalize.hs:1183 `, D.link "Hint" "Read" "imports" "to see how 'import' declarations work in Elm."`
- compiler/src/Reporting/Error/Canonicalize.hs:1352 `, "is", "replaced", "by", D.green "(/=)", "in", "Elm.", "It", "is", "meant"`
- compiler/src/Reporting/Error/Canonicalize.hs:1360 `, "in", "Elm.", "We", "use", D.green "(==)", "for", "everything!"`
- compiler/src/Reporting/Error/Canonicalize.hs:1367 `, "Elm", "has", "a", D.green "modBy", "function."`
- compiler/src/Reporting/Error/Canonicalize.hs:1369 `, "<https://package.elm-lang.org/packages/elm/core/latest/Basics#modBy>"`
- compiler/src/Reporting/Error/Type.hs:765 `["to","learn","why","Elm","does","not","implicitly","convert"`
- compiler/src/Reporting/Error/Type.hs:801 `"Elm does not have “truthiness” such that ints and strings and lists\`
- compiler/src/Reporting/Error/Type.hs:1022 `"There are no values in Elm that are both "`
- compiler/src/Reporting/Error/Type.hs:1753 `, D.link "Note" "Read" "implicit-casts" "to learn why Elm does not implicitly convert Ints to Floats."`
- compiler/src/Reporting/Error/Type.hs:1838 `, D.link "Note" "Read" "implicit-casts" "to learn why Elm does not implicitly convert Ints to Floats."`
- compiler/src/Reporting/Error/Type.hs:1873 `, D.link "Note" "Read" "implicit-casts" "to learn why Elm does not implicitly convert Ints to Floats."`
- compiler/src/Reporting/Error/Type.hs:1992 `"In Elm a type variable in an annotation is always a new variable, even when an annotation\`
