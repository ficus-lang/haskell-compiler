## Requirements

- macOS on Apple silicon (arm64). `bin/fmn` is built for macOS 14 or later and links only system libraries; it is tested on
  macOS 15, not on macOS 14.
- The Xcode command line tools, for the C compiler (`cc` is clang): `xcode-select --install`.
- Network access to https://package.elm-lang.org and https://github.com when a project first needs a package. Packages are kept
  in `~/.firmiana` (`FIRMIANA_HOME` moves it). Elm's `~/.elm` is never touched.
- Optional, for WebAssembly: wasi-sdk 34. Download `wasi-sdk-34.0-arm64-macos.tar.gz` from
  https://github.com/WebAssembly/wasi-sdk/releases/tag/wasi-sdk-34, unpack it, remove its quarantine
  (`xattr -dr com.apple.quarantine FOLDER`), and set `WASI_SDK_PATH` to the unpacked folder (or put it at `/opt/wasi-sdk`).
- Optional: node, only for `fmn repl` and to run JavaScript output yourself.

The guide in `docs/guide` was written for Linux. There are no desktop apps (`--output=NAME.gui`) on macOS.

## Unpack and set the PATH

In the folder that holds the download:

```
tar -xzf firmiana-@VERSION@-macos-arm64.tar.gz
xattr -d com.apple.quarantine firmiana-@VERSION@-macos-arm64/bin/fmn
export PATH="$PWD/firmiana-@VERSION@-macos-arm64/bin:$PATH"
fmn version
```

The program is not signed or notarized: a browser download is quarantined and macOS refuses to start it, and the `xattr` line
lifts that (if it says `No such xattr`, there was nothing to lift). The last line prints the version (with its commit and date),
then `based on Elm 0.19.3`. To keep the setting, add the `export` line, with the full path of the folder, to your shell's start
file. Keep the folder's layout: `fmn` finds its files in `share/`, beside `bin/`.

