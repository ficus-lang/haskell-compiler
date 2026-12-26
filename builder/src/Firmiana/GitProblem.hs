{-# OPTIONS_GHC -Wall #-}
-- | REG-R1 (docs/notes/REGISTRY.md §2): what goes wrong with a git package, and its report.
module Firmiana.GitProblem
  ( Problem(..)
  , toReport
  )
  where


import qualified Data.List as List

import qualified Elm.Package as Pkg
import qualified Elm.Version as V
import qualified Reporting.Doc as D
import qualified Reporting.Exit.Help as Help


data Problem
  = GitMissing
  | MovedTag Pkg.Name V.Version String String String      -- url, the locked commit, the commit now
  | MissingTag Pkg.Name V.Version String [V.Version]       -- url, the version tags there are
  | NoVersionTags Pkg.Name String                          -- url
  | TreeDiffers Pkg.Name V.Version String String String    -- url, the locked tree hash, the hash now
  | BadTree Pkg.Name V.Version String String               -- the path (or ""), why
  | GitFailed Pkg.Name String [String] String              -- url, git's arguments, git's stderr
  | NotLocked Pkg.Name V.Version                           -- --locked, and no entry
  | OfflineMissing Pkg.Name V.Version                      -- --offline, and the commit is not in the mirror
  | BadLock
  | ElmPackageVersion Pkg.Name                             -- a version given for a package of Elm's site
  | GitIntoPackage Pkg.Name                                -- install into a package (ranges: R2)
  | NotFirmianaProject String                                 -- what was asked: a version, --update, ...
  | ElmFromGit Pkg.Name                                    -- REG-R1b (Firmiana.GitPolicy): a name of Elm's or of the kit
  | ForeignSource Pkg.Name String String                   -- the lock's source, the package's own
  | NoElmList Pkg.Name                                     -- no list of Elm's packages to check the name against


toReport :: Problem -> Help.Report
toReport problem =
  case problem of
    GitMissing ->
      Help.report "GIT NOT FOUND" Nothing
        "This project uses packages from git repositories, but I cannot find `git` on your PATH."
        [ D.reflow "Install git (on Windows: Git for Windows, which puts git.exe on the PATH) and try again." ]

    MovedTag pkg vsn url locked now ->
      Help.report "MOVED TAG" (Just "firmiana.lock")
        ("The tag " ++ V.toChars vsn ++ " of " ++ Pkg.toChars pkg ++ " points at a different commit than when it was locked:")
        [ D.indent 4 $ D.vcat
            [ D.fromChars ("locked:  " ++ short locked ++ "  (firmiana.lock)")
            , D.fromChars ("now:     " ++ short now ++ "  (" ++ url ++ ")")
            ]
        , D.reflow ("A published version must never change, so I will not use it. If you trust the new commit, run `fmn install --update "
            ++ Pkg.toChars pkg ++ "`. Ask the author why the tag moved.")
        ]

    MissingTag pkg vsn url versions ->
      Help.report "MISSING TAG" (Just "firmiana.lock")
        ("I need " ++ Pkg.toChars pkg ++ " " ++ V.toChars vsn ++ ", but " ++ url ++ " has no tag " ++ V.toChars vsn ++ " or v" ++ V.toChars vsn ++ ".")
        [ if null versions
            then D.reflow "It has no version tags at all."
            else D.reflow ("Its version tags are: " ++ List.intercalate ", " (map V.toChars (List.sort versions)))
        , D.reflow ("If the package is in your cache, `--offline` still builds. Otherwise pick another version with `fmn install --update "
            ++ Pkg.toChars pkg ++ " X.Y.Z`.")
        ]

    NoVersionTags pkg url ->
      Help.report "NO VERSIONS" Nothing
        (url ++ " has no tag that names a version (X.Y.Z or vX.Y.Z), so I cannot install " ++ Pkg.toChars pkg ++ " from it.")
        [ D.reflow "A version of a package is a tag of its repository, like 1.0.0." ]

    TreeDiffers pkg vsn url locked now ->
      Help.report "CHANGED TREE" (Just "firmiana.lock")
        ("The files of " ++ Pkg.toChars pkg ++ " " ++ V.toChars vsn ++ " are not the ones that were locked:")
        [ D.indent 4 $ D.vcat
            [ D.fromChars ("locked:  " ++ locked ++ "  (firmiana.lock)")
            , D.fromChars ("now:     " ++ now ++ "  (" ++ url ++ ")")
            ]
        , D.reflow "I removed the copy in the package cache and fetched it again, and it still differs, so I will not use it. A published version must never change."
        , D.reflow ("If you trust the new files, run `fmn install --update " ++ Pkg.toChars pkg ++ "`.")
        ]

    BadTree pkg vsn path why ->
      Help.report "PACKAGE REFUSED" Nothing
        ("I cannot use " ++ Pkg.toChars pkg ++ " " ++ V.toChars vsn ++ (if null path then "" else ": the file " ++ path) ++ " " ++ why ++ ".")
        [ D.reflow "A package's files must be the same on every system, so I refuse symbolic links and names that some systems cannot keep." ]

    GitFailed pkg url args err ->
      Help.report "GIT FAILED" Nothing
        ("I ran git for " ++ Pkg.toChars pkg ++ " (" ++ url ++ ") and it failed:")
        [ D.indent 4 $ D.fromChars ("git " ++ unwords args)
        , D.indent 4 $ D.vcat (map D.fromChars (take 12 (lines err)))
        , D.reflow "Is the repository there, and public? Are you online? (`--offline` uses only what is in the cache.)"
        ]

    NotLocked pkg vsn ->
      Help.report "NOT IN FIRMIANA.LOCK" (Just "firmiana.lock")
        ("Your project needs " ++ Pkg.toChars pkg ++ " " ++ V.toChars vsn ++ " from git, but firmiana.lock does not have it, and --locked does not let me add it.")
        [ D.reflow ("Run `fmn install " ++ Pkg.toChars pkg ++ " " ++ V.toChars vsn ++ "` and commit firmiana.lock.") ]

    OfflineMissing pkg vsn ->
      Help.report "NOT IN THE CACHE" Nothing
        ("With --offline I can only use what is in the package cache, and " ++ Pkg.toChars pkg ++ " " ++ V.toChars vsn ++ " is not there.")
        [ D.reflow "Run the command once without --offline." ]

    BadLock ->
      Help.report "BAD FIRMIANA.LOCK" (Just "firmiana.lock")
        "I cannot read firmiana.lock: it is not a lock file of this compiler."
        [ D.reflow "It is written by `fmn install` and `fmn make`. If it was edited by hand, take it back from version control, or remove it and run `fmn install` for each git package again." ]

    ElmPackageVersion pkg ->
      Help.report "VERSION OF AN ELM PACKAGE" Nothing
        (Pkg.toChars pkg ++ " is a package of Elm's site, and I install those without a version.")
        [ D.indent 4 $ D.green (D.fromChars ("fmn install " ++ Pkg.toChars pkg))
        , D.reflow "A version is given only for a package from git."
        ]

    GitIntoPackage pkg ->
      Help.report "GIT PACKAGE IN A PACKAGE" Nothing
        ("I cannot add " ++ Pkg.toChars pkg ++ ", a package from git, to a package yet: a package depends on ranges of versions, and ranges of git tags come later.")
        [ D.reflow "An application can depend on it." ]

    NotFirmianaProject what ->
      Help.report "NOT A FIRMIANA PROJECT" Nothing
        ("I can only " ++ what ++ " in a Firmiana project: one with a firmiana.json, or a \"firmiana\" object in its elm.json.")
        [ D.reflow "Packages from git, versions given to `install`, and --update, --offline and --locked are Firmiana things. An elm.json project without a \"firmiana\" object works as with Elm."
        , D.reflow "To make this a Firmiana project, add \"firmiana\": {} to its elm.json (or use a firmiana.json in place of the elm.json: a folder with both is refused)."
        ]

    ElmFromGit pkg ->
      Help.report "ELM PACKAGE FROM GIT" Nothing
        (Pkg.toChars pkg ++ " is a package of Elm's, so I will not take it from a git repository.")
        [ D.reflow "The packages on Elm's site, those of the kit that comes with fmn, and all by the authors elm and elm-explorations never come from git."
        , D.reflow ("Name it in the \"dependencies\" of elm.json instead (`fmn install " ++ Pkg.toChars pkg
            ++ "` does that). If firmiana.lock has an entry for it, remove that entry first.")
        ]

    ForeignSource pkg source own ->
      Help.report "BAD FIRMIANA.LOCK" (Just "firmiana.lock")
        ("firmiana.lock takes " ++ Pkg.toChars pkg ++ " from a place that is not its repository:")
        [ D.indent 4 $ D.vcat
            [ D.fromChars ("locked:  " ++ source)
            , D.fromChars ("own:     " ++ own)
            ]
        , D.reflow ("A package is taken only from the repository of its name. Remove the entry and run `fmn install " ++ Pkg.toChars pkg ++ "` again.")
        ]

    NoElmList pkg ->
      Help.report "NO LIST OF ELM PACKAGES" Nothing
        ("I will not take " ++ Pkg.toChars pkg ++ " from git: I cannot check that it is not a package of Elm's site.")
        [ D.reflow "There is no cached list of Elm's packages, and with --offline (or without a network) I cannot fetch one. Run the command once online, without --offline." ]


short :: String -> String
short =
  take 8
