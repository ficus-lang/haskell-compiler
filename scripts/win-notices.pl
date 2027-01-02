# RELEASE-2: THIRD-PARTY-NOTICES of the Windows kit. fmn.exe is the compiler written in Firmiana (no GHC runtime, no GMP), linked
# statically by llvm-mingw with its own C kernels and zlib; so the list differs from the Linux one. Takes what the two share from
# THIRD-PARTY-NOTICES, and appends the section of the GUI host's Windows files. Fails when a text it takes is no longer there.
# usage: perl win-notices.pl THIRD-PARTY-NOTICES THIRD-PARTY-NOTICES-WINDOWS COPYING.winpthreads.txt > out
use strict; use warnings;

sub slurp { open my $h, '<', $_[0] or die "win-notices.pl: $_[0]: $!\n"; local $/; my $t = <$h>; $t =~ s/\r//g; return $t; }
my ($all, $win, $threads) = map { slurp($_) } @ARGV;
my $rule = '=' x 100 . "\n";

# blocks: [ title, body ]
my @blocks;
my @parts = split /^=+\n([0-9]+\. [^\n]*)\n=+\n/m, $all;
shift @parts;
while (@parts) { push @blocks, [ shift @parts, shift @parts ]; }
sub block { my ($re) = @_; my @b = grep { $_->[0] =~ $re } @blocks; die "win-notices.pl: no section $re\n" unless @b; return @b; }
sub body { my $t = $_[0]; $t =~ s/\A\n+//; $t =~ s/\n+\z/\n/; return $t; }

sub section { my ($title, @text) = @_; return "\n$rule$title\n$rule\n" . join("\n", @text); }

# section 3: Haskell libraries whose code fmn.exe has in translation, or whose behaviour its own code follows
my ($libs) = block(qr/^4\. Haskell libraries/);
my @names = qw(ansi-terminal-1.0.2 ansi-terminal-types-0.11.5 ansi-wl-pprint-0.6.9 containers-0.7 edit-distance-0.2.2.1
               filepath-1.5.4.0 scientific-0.3.10.0 utf8-string-1.0.2);
my %lic;
for my $chunk (split /^(?=---- \S+ \()/m, $libs->[1]) {
  $lic{$1} = $chunk if $chunk =~ /\A---- (\S+) \(/;
}
my @lic = map { die "win-notices.pl: no licence text of $_\n" unless $lic{$_}; body($lic{$_}) } @names;
my ($rts) = block(qr/^2\. GHC [0-9.]+ runtime system/);

my @runtime = block(qr/^6\. /);
my ($musl) = block(qr/^3\. musl libc/);
my ($packages) = block(qr/^7\. Elm packages/);
my @reactor = block(qr/^8\. /);
my ($playground) = block(qr/^9\. CodeMirror/);

$win =~ s/\A\s*=+\n10\. ([^\n]*)\n=+\n// or die "win-notices.pl: the Windows section does not start as expected\n";
my $wintitle = $1;

print <<"T";
THIRD-PARTY NOTICES for Firmiana (Windows x86-64)

Firmiana is a fork of the Elm compiler (Copyright 2012-present Evan Czaplicki, BSD-3-Clause): see the file LICENSE.
bin\\fmn.exe also contains the software listed below. Each part stays under its own licence. It is the Firmiana compiler written
in Firmiana, built with llvm-mingw: it has no GHC runtime system and no GMP.

 1. mingw-w64 runtime and winpthreads
 2. zlib
 3. Haskell libraries
 4. Code in the runtime that fmn embeds (and copies into the programs it builds)
 5. Elm packages embedded in fmn
 6. marked and the Source fonts (used by `fmn reactor`)
 7. CodeMirror and its helper packages, and Elm packages, in the page that `fmn playground` serves
 8. Files for Windows apps in share\\firmiana\\ (not in the binary)
T

print section('1. mingw-w64 runtime and winpthreads (llvm-mingw 20261202)',
  "bin\\fmn.exe is linked statically with parts of the mingw-w64 runtime, whose notices are in section 8 below, and with\n"
  . "winpthreads, whose notice follows. The compiler support code of LLVM (compiler-rt) that is linked in is under Apache-2.0 with\n"
  . "the LLVM exception, which asks for no notice in a binary.\n",
  "---- winpthreads (COPYING.winpthreads.txt) ----\n", body($threads));

# zlib's own source files are in the binary (the copy in the Haskell package zlib 0.7.0.0)
print section('2. zlib 1.3.1: zlib licence', "bin\\fmn.exe has the zlib library compiled into it.\n", <<'T');
  (C) 1995-2024 Jean-loup Gailly and Mark Adler

  This software is provided 'as-is', without any express or implied
  warranty.  In no event will the authors be held liable for any damages
  arising from the use of this software.

  Permission is granted to anyone to use this software for any purpose,
  including commercial applications, and to alter it and redistribute it
  freely, subject to the following restrictions:

  1. The origin of this software must not be misrepresented; you must not
     claim that you wrote the original software. If you use this software
     in a product, an acknowledgment in the product documentation would be
     appreciated but is not required.
  2. Altered source versions must be plainly marked as such, and must not be
     misrepresented as being the original software.
  3. This notice may not be removed or altered from any source distribution.

  Jean-loup Gailly        Mark Adler
  jloup@gzip.org          madler@alumni.caltech.edu
T

print section('3. Haskell libraries',
  "Parts of fmn.exe are translations into Firmiana of code of the libraries below, or follow them. The parts that stand for\n"
  . "GHC's base library are under the Glasgow Haskell Compiler License, the first text.\n",
  body($rts->[1]), @lic);

my @run = map { my $h = $_->[0]; $h =~ s/^[0-9]+\. //; ("---- $h ----\n", body($_->[1])) } @runtime;
s/\(full text in section 3\)/(full text below)/ for @run;
print section('4. Code in the runtime that fmn embeds', @run, "---- " . substr($musl->[0], 3) . " ----\n", body($musl->[1]));

my $pk = body($packages->[1]);
print section('5. ' . substr($packages->[0], 3), $pk);
print section('6. marked and the Source fonts', map { my $t = $_->[0]; $t =~ s/^8\. //; ("---- $t ----\n", body($_->[1])) } @reactor);
my $pg = body($playground->[1]);
$pg =~ s/section 7/section 5/g;
print section('7. ' . substr($playground->[0], 3), $pg);
$win =~ s/share\/firmiana\//share\\firmiana\\/g;
$wintitle =~ s/share\/firmiana\//share\\firmiana\\/;
print section("8. $wintitle", body($win));
