# PKG-FMN: packages with .fmn modules

28 Dec 2026, branch feat/pkg-fmn from fix/post57 82c1ffa2f. A package may have .fmn modules, as the project itself and as a dependency.

## Rules

- A .fmn module of a package is compiled in the mode of a .fmn module of an application. It may import the modules that only Firmiana
  has (`Vector`, `Lazy`, `LList`, `Iter`, `Utf8`, `Concurrent`, ... : the table of Firmiana.JsOverlay).
- A .elm module beside it follows Elm 0.19.3: no Firmiana syntax, and an import of such a module is MODULE NOT FOUND.
- A package without a .fmn module takes the old path in Elm.Details, unchanged. `fmnpkgcmds.py` compares 24 results with elmficPOST57 (of the C, without the embedded runtime: INTEG-40).
- What the package sees depends on its own dependency list, not on the application: `FileSystem.readBytes` is there when the package
  lists elm/bytes. So one `artifacts-firmiana.dat` is right for every application.

## How

- `Firmiana.FmnPackage` finds, orders and compiles the modules of a dependency; Elm.Details calls it when `src` has a .fmn module. The
  text of an overlay module comes from the compiler, and it is compiled as `author/project`, as in an application. Its types and its
  marker names are therefore the same ones, and the back ends know them. A copy in several packages is merged by name.
- As the project, the package gets the overlay directory of an application (Build.makeEnv, Make, Diff, Bump).
- Errors in a dependency are shown in full, with the package and its version (Reporting.Exit.FmnPackage). Elm shows only
  PROBLEM BUILDING DEPENDENCIES.

## Two older faults, repaired

Both are in elmficPOST57 too.

- A build to JavaScript after one to C used the `d.dat` and `o.dat` of the build to C. The package objects in them were not elaborated
  for JavaScript, which did no harm while every package was Elm code; with a .fmn package the program was refused (NOT AVAILABLE IN
  JAVASCRIPT YET). The program could also import a package that is only an indirect dependency. Now such a build makes the details
  again (Details.load, by Firmiana.BackendMark).
- With elm/bytes or elm/time as an indirect dependency only, a first build to JavaScript of a program that imports `FileSystem` or
  `Console` failed: MODULE NOT FOUND, `Bytes`. In a build to JavaScript these modules now have the `Bytes` and `Time` functions only
  when the package is a direct dependency. A build to C keeps them for an indirect one.

## Refused

- `extern` declarations in a dependency (PACKAGE WITH EXTERNS). Packages with a `c-ffi` manifest are refused as before.
- A module that is there as .elm and as .fmn (AMBIGUOUS IMPORT).
- `derive` in a build to JavaScript, as in an application.
- `fmn publish` of such a package (FIRMIANA PACKAGE).

## `firmiana.lock`

It is written for a Firmiana project: one with `firmiana.json`, or with a `"firmiana"` object in elm.json. Checked: such an application
gets the commit and the tree hash of lazy-list. An application without either gets UNKNOWN PACKAGE for a git package, and no lock.

An empty `"firmiana": {}` is enough (part `lock` of the test: `firmiana-lang/probe`, .elm only, with and without a version). `install`
never adds that object; it keeps one that is there. A Firmiana project still gets no lock entry for a package that Elm's registry
lists: it is installed as Elm does it.

## Open questions

1. How does a package say which Firmiana version it needs? Today nothing checks it; an older Firmiana reports a missing module.
2. May a package have externs and C sources, and who allows them?
3. A package project cannot take a git package as its own dependency through a lock: `firmiana.lock` is for applications.

## Test

`firmiana-tests/t5/fmnpkgcmds.py`, gate step `fmnpkgcmds` (85 checks); part gitpkg of `e1smoke.py` runs it with the self-hosted compiler.
