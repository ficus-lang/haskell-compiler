# WIN-C: files and the rest of the system layer on Windows (2026-12-15)

Branch `feat/win-c` from integ/dec15b bde6aa98. Every program that builds for Linux now builds with `--target=win64`, `FileSystem`
included. **Tested under Wine 11.23 only.** Guide: section 6.4.

## How it works

| Item | Where | What |
|---|---|---|
| FileSystem | `fmn_win_fs.h` | the calls of `fmn_fs.h` over the wide Win32 functions (the macro `FMN_FS`: the plain name on Linux). Windows errors become errno values, so the error constructors are made by the same code. Paths of 240 and more characters get `\\?\`. Times have 100 ns steps |
| Zone name | `fmn_win_zone.h` | ICU's `icu.dll` (Windows 10 1903), loaded from System32 at the first use. With `TZ` set the offset is ICU's too, because the C runtime reads only forms like `EST5EDT`. Without `icu.dll`: "UTC" and the C runtime's offset, as before |
| Closed pipe | `fmn_win_out.h` | a write to stdout or stderr that is a pipe without a reader ends the program with exit code **141**, which a Linux shell shows for SIGPIPE |
| Refused connection | `fmn_win_wait.h`, `fmn_loop.h` | a refusal is kept with its socket until a watch has been told, also when the socket is watched again |

## FileSystem: what differs from Linux

- Names that Windows cannot have (`< > : " | ? *`, control characters, a dot or space at the end, device names): `ENOENT` where the file
  must exist, `EINVAL` where it would be made. `NUL` alone is the null device. Over 255 characters: `ENAMETOOLONG`.
- `/` and `\` both separate. Upper and lower case name the same file. `..` is removed from the text: `missing/../a` is `a`, and after a
  link it means the folder that holds the link.
- A file that another program has locked: retried for 0.1 s, then `EBUSY`.
- Modes are 0644, 0444 (read-only) and 0755 (folder). A folder's size is 0.
- Removing and renaming also work on read-only files, as on Linux. On open files they need Windows 10 1709, NTFS, and that the
  other program shares the file.
- A name with half a surrogate pair is listed with U+FFFD, so it cannot be opened by that name.

## Other limits

- Exit code 141: not for stdio calls in a C shim's own file. A full disk behind stdout does not end the program, as on Linux.
- Before Windows 10 2004 `WSAPoll` does not report a refusal; the record of it comes from `FD_CONNECT` and `select`. Wine reports it,
  so the old way is tested with a switch (`FMN_WIN_OLD_POLL=1`).

## Linux

The objects are the same: `firmiana-tests/win/linux_objects.py --ref elmficINTEG15`, gcc and clang `-O2`, `--rc` and `--no-rc`, 32 programs,
128 of 128. The C text of some programs changes (Windows sections); `identity-expect.txt` says so.

A new runtime header must be named in two lists: `fmn_win_out.h` in the prelude of `firmiana-tests/examples.py`, and the system headers it
reads in `fmn_mt_exit.h` (checked by t1c3r's `late_headers` in t1c4 and t1c4r).

## Tests

`firmiana-tests/win/fscases.py`, in the kit and the gate step `win`: the FileSystem programs of the io step and `win-fs-*`, `win-pipe*`,
`win-zone*`, `win-refused*`. The expected output is that of a Linux build; a table in `fscases.py` holds the differences above.
`kit.py --label WIN-C` writes the name and commit into `results.txt` and the folder name. A case that lacks a right or a feature is
`SKIP` with its reason. Under Wine a second pass uses a stand-in `icu.dll` (`icu_standin.c`) and a 2 MB disk.

**Only real Windows can tell** (`FiccusDevel/results/winc-kit`): Microsoft's ICU; access rights on folders; replacing and renaming open
files; a rename that changes only the case; half surrogates; symbolic links (they need developer mode); a real full disk; a refusal as told by
Windows itself. Wine differs from Windows in some of these; its results are in `EXPECTED.wine.out`, and the kit on Windows does not use them.
The fallbacks for older Windows versions have not run anywhere.

## What WIN-D needs (`fmn` itself on Windows)

Two ways: GHC on Windows with the Haskell sources, or the self-hosted compiler cross-built with `--target=win64`. The second needs no
Windows machine to build and is the better first try.

| Part | Haskell | Self-hosted |
|---|---|---|
| Null device | `NativeHarden.hs:83`, `FirmianaTest.hs:305` open `/dev/null`: use `NUL` | the same sources |
| Processes | `process` does it; `GuiCmd.hs:148` uses `execv` and a signal: start and wait instead | `t5_io.c`: `CreateProcessW`, quoting, threads for the captured streams |
| Locks, real path, home folder | libraries | `t5_io.c` lists them: `LockFileEx`, `GetFinalPathNameByHandleW`, `SHGetKnownFolderPath` |
| Paths | `filepath` follows the system | `T5.FilePath` is POSIX only: drives, `\`, `.exe` |
| Files | `Chmod.hs` calls `chmod`: on Windows only the read-only bit, not needed there | `t5_io.c` has its own file calls: use `fmn_win_fs.h`'s, for long and UTF-8 paths |
| Network | `http-client` with tls: the certificate store | `t5_http.c`: libcurl (Schannel) and zlib for Windows |
| C compiler | `Win64.hs` already tries `clang` and `gcc` there. A native build with no `--target` must mean win64 | the same |
| Tests | a run on Windows without bash | Wine: suite programs, C output equal to Linux's |
