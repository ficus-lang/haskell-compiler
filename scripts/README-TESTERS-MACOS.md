## Requirements

- macOS 14 or later on Apple silicon (arm64). Built and tested on macOS 15 (GitHub's runner); `bin/ficus` links only system libraries.
- The Xcode command line tools, for the C compiler (`cc` is clang): `xcode-select --install`.
- The binary is not signed or notarized. A browser download is quarantined and macOS refuses to start it; from the unpacked
  directory run once: `xattr -d com.apple.quarantine bin/ficus`
- Network access to https://package.elm-lang.org and https://github.com the first time you start a project: the packages are
  cached in `~/.ficus` (override with `FICUS_HOME`). Elm's `~/.elm` is never touched.
- For WebAssembly only: wasi-sdk 34 for arm64 macOS. Download `wasi-sdk-34.0-arm64-macos.tar.gz` from
  https://github.com/WebAssembly/wasi-sdk/releases/tag/wasi-sdk-34, unpack it, remove its quarantine
  (`xattr -dr com.apple.quarantine DIR`), and set `WASI_SDK_PATH` to that directory (or put it at `/opt/wasi-sdk`).
  WebAssembly output has not been tested on macOS.
- node, only for `ficus repl` and for running JavaScript output yourself. `ficus reactor` needs no node.

There is no desktop app (`--output=x.gui`) on macOS.

The licences of what is inside the binary are in `THIRD-PARTY-NOTICES`. The guide in `docs/guide` was written for Linux.
The measurements below were made on Linux.

