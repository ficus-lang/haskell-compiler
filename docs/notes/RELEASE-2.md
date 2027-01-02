# RELEASE-2: how a release is made (2 Jan 2027)

The release tag is one commit; all kits are built from it. Heavy steps run under `firmiana-tests/gatelock.sh run -x NAME`.

1. Set the version (`compiler/src/Firmiana/Dist.hs`), finish texts and notices, commit, push.
2. Check the desktop host's release folder against its `dist/SHA256SUMS`.
3. macOS: `git push origin COMMIT:refs/heads/ci/macN`. Download the artifact `macos-kit`.
4. Linux: `GUI_HOST_DIR=HOST scripts/dist.sh --static OUT`. Keep the relink archive with the kit.
5. Windows: `GUI_HOST_DIR=HOST REF=LINUX_FMN scripts/dist-win.sh OUT`, then
   `REF=LINUX_FMN scripts/dist-win-testkit.sh OUT/firmiana-V-windows-x86_64.zip` (needs the commit of `test/win-kit2`).
   `LINUX_FMN`: a build of the same compiler sources.
6. Test on Windows:
   - make a DRAFT release tagged `wintest-vV` holding both zips;
   - on a branch `ci/winN` at the release commit, add one commit with `.github/win/kits.sha256`
     (`python3 .github/win/wintest.py pins --release wintest-vV ZIP ZIP > .github/win/kits.sha256`);
   - push it. The run must be green; read its artifact `logs`.
7. Put the three kits and the relink archive into one folder: `scripts/release.sh FOLDER` (writes `SHA256SUMS`, `SIZES.md`).
8. Publish those four files and `SHA256SUMS`. Never publish the test kit; delete the `wintest` draft.

When a tool's version changes (llvm-mingw, wasi-sdk, wasmtime), change its checksum in `windows.yml` or `mac.yml`, and the
READMEs in `scripts/`. `kitcheck.py` runs inside `dist.sh`, `dist-win.sh` and `release.sh`.
