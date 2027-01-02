#!/bin/bash
# RELEASE-2: checks the files of a release and writes SHA256SUMS and SIZES.md beside them. It uploads nothing and changes
# nothing else. Run on Linux x86-64: the Linux kit's fmn says which commit the release is.
# usage: scripts/release.sh DIR      DIR holds exactly, for the version of compiler/src/Firmiana/Dist.hs:
#   firmiana-<version>-linux-x86_64.tar.gz    firmiana-<version>-windows-x86_64.zip
#   firmiana-<version>-macos-arm64.tar.gz     firmiana-<version>-relink.tar.gz
# Checked: the names; that each kit passes kitcheck.py; that all three binaries name the version and one commit (not "+dirty"),
# and that the relink archive holds the same commit.
set -eu
R=$(cd "$(dirname "$0")/.." && pwd)
[ $# = 1 ] && [ -d "$1" ] || { echo "usage: scripts/release.sh DIR" >&2; exit 2; }
D=$(cd "$1" && pwd)
export PYTHONDONTWRITEBYTECODE=1
VERSION=$(sed -n 's/^firmianaVersion = "\(.*\)"$/\1/p' "$R/compiler/src/Firmiana/Dist.hs")
[ -n "$VERSION" ] || { echo "release.sh: cannot read the version" >&2; exit 1; }
rm -f "$D/SHA256SUMS" "$D/SIZES.md"

python3 - "$D" "$VERSION" <<'PY'
import os, re, subprocess, sys, tarfile, tempfile, zipfile

d, version = sys.argv[1], sys.argv[2]
kits = {"linux": "firmiana-%s-linux-x86_64.tar.gz", "windows": "firmiana-%s-windows-x86_64.zip", "macos": "firmiana-%s-macos-arm64.tar.gz"}
names = {k: v % version for k, v in kits.items()}
relink = "firmiana-%s-relink.tar.gz" % version


def fail(why):
    sys.exit("release.sh: FAIL " + why)


got, want = set(os.listdir(d)), set(names.values()) | {relink}
if got != want: fail("the folder must hold exactly the four files; missing %s, not expected %s" % (sorted(want - got), sorted(got - want)))


def binary(kit):
    path = os.path.join(d, names[kit])
    top = names[kit].rsplit(".tar.gz", 1)[0].rsplit(".zip", 1)[0]
    member = top + ("/bin/fmn.exe" if kit == "windows" else "/bin/fmn")
    try:
        if kit == "windows":
            with zipfile.ZipFile(path) as z: return z.read(member)
        with tarfile.open(path) as t: return t.extractfile(member).read()
    except KeyError:
        fail("%s has no %s" % (names[kit], member))


linux = binary("linux")
if linux[:4] != b"\x7fELF": fail("the Linux fmn is not an ELF program")
with tempfile.TemporaryDirectory() as tmp:
    exe = os.path.join(tmp, "fmn"); open(exe, "wb").write(linux); os.chmod(exe, 0o755)
    said = subprocess.run([exe, "version"], capture_output=True, text=True, timeout=60).stdout
m = re.match(r"\S+ (\S+) \(([0-9a-f]{8})(\+dirty)?, ([0-9-]+)\)", said)
if not m: fail("the Linux fmn says %r" % said)
if m.group(1) != version: fail("the Linux fmn is version %s, not %s" % (m.group(1), version))
if m.group(3): fail("the Linux fmn was built from uncommitted changes")
commit, date = m.group(2), m.group(4)

for kit, magic in (("windows", b"MZ"), ("macos", b"\xcf\xfa\xed\xfe")):
    data = binary(kit)
    if not data.startswith(magic): fail("the %s fmn is not a program of that system" % kit)
    if version.encode() not in data: fail("the %s fmn does not name version %s" % (kit, version))
    if commit.encode() not in data: fail("the %s fmn does not name commit %s, which the Linux fmn does" % (kit, commit))
    if (commit + "+dirty").encode() in data: fail("the %s fmn was built from uncommitted changes" % kit)

with tarfile.open(os.path.join(d, relink)) as t:
    members = [i for i in t if i.isfile()]
    if not any(os.path.basename(i.name) == "relink.sh" for i in members): fail("%s has no relink.sh" % relink)
    if not any(commit.encode() in t.extractfile(i).read() for i in members):
        fail("%s holds no file that names commit %s: it is not of this build" % (relink, commit))

print("release.sh: version %s, commit %s (%s) in all three kits and the relink archive" % (version, commit, date))
with open(os.path.join(d, "SIZES.md"), "w") as f:
    f.write("Firmiana %s, commit %s (%s)\n\n| file | bytes | MB |\n|---|---|---|\n" % (version, commit, date))
    for n in sorted(want):
        size = os.path.getsize(os.path.join(d, n))
        f.write("| %s | %d | %.1f |\n" % (n, size, size / 1e6))
PY
for kit in "$D"/firmiana-"$VERSION"-{linux-x86_64.tar.gz,windows-x86_64.zip,macos-arm64.tar.gz}; do
  python3 "$R/scripts/kitcheck.py" "$kit" | grep -v '^kitcheck: build path'
  [ "${PIPESTATUS[0]}" = 0 ] || { echo "release.sh: FAIL kitcheck: $(basename "$kit")" >&2; rm -f "$D/SIZES.md"; exit 1; }
done
(cd "$D" && sha256sum -- *.tar.gz *.zip | LC_ALL=C sort -k2 > SHA256SUMS && sha256sum -c --quiet SHA256SUMS)
cat "$D/SIZES.md" "$D/SHA256SUMS"
