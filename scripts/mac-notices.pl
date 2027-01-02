# MAC-1: THIRD-PARTY-NOTICES (written for the static Linux build) as the macOS tarball has it. Fails when a text it
# replaces is no longer there.     usage: perl mac-notices.pl < THIRD-PARTY-NOTICES > out
use strict; use warnings;
my $t = do { local $/; <STDIN> };
sub sub1 { my ($re, $new) = @_; $t =~ s/$re/$new/ or die "mac-notices.pl: no match for $re\n"; }
sub1(qr/\(Linux x86-64, statically linked\)\n/, <<'T');
(macOS arm64)

This is the macOS build. GMP, the GHC runtime system and the Haskell libraries are linked statically. The C system
libraries (libSystem, libiconv, zlib, ncurses, libffi and the like) are the ones of your macOS and are not included, so
the entries below for musl, libgcc and the Linux copies of ncurses, zlib and libffi do not apply to this binary (the musl
licence text stays because section 6 refers to it).
T
sub1(qr/\(the build uses Alpine Linux 3\.20's package of GMP 6\.3\.0, unmodified\)/, "(the build uses the copy that comes with GHC 9.10.3, unmodified)");
sub1(qr/WRITTEN OFFER\..*?cost of providing the copy\.\n/s, <<'T');
RELINKING. The complete source of fmn and its build scripts are public at https://github.com/firmiana-lang/haskell-compiler
at the tagged release commit of this build (`fmn version` prints that commit), and cabal.project.freeze there names every
library version, so fmn can be built and linked again with a modified version of GMP.

WRITTEN OFFER. That source and those build scripts are also published with each release, at
https://github.com/firmiana-lang/haskell-compiler/releases (the "Source code" files; the file
firmiana-@VERSION@-relink.tar.gz there holds the object files of the Linux build only). The offer is valid for at least three
years from the date you received the tarball, at no more than the cost of providing the copy.
T
print $t;
