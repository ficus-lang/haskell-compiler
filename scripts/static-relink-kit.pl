# DIST-pack-2: run by scripts/dist-static.sh inside the build container after the build. Packs /build/out/firmiana-relink.tar.gz:
# the object files of fmn, the compiled dependency libraries and a relink.sh, so that fmn can be linked again
# against a changed GMP (LGPL).     usage: perl static-relink-kit.pl BUILDDIR BINARY
use strict; use warnings; use JSON::PP;
my ($dist, $bin) = @ARGV;
open my $f, '<', "$dist/cache/plan.json" or die "no plan.json: $!";
my $plan = decode_json(do { local $/; <$f> });
my ($exe) = grep { ($_->{'component-name'} // '') eq 'exe:fmn' } @{ $plan->{'install-plan'} };
die "no exe:fmn in plan.json\n" unless $exe;
my $obj = $bin; $obj =~ s{/fmn$}{/fmn-tmp};
die "no object directory $obj\n" unless -d $obj;
my ($db) = glob('/build/cabal/store/ghc-*/package.db');
die "no package database\n" unless $db;
my $ids = join " \\\n  ", map { "-package-id $_" } sort @{ $exe->{depends} };
open my $s, '>', '/build/relink.sh' or die;
print $s <<"SH";
#!/bin/sh
# Links fmn again from its object files. Run inside the image of Containerfile.static, after unpacking
# this kit at / and putting the changed libgmp.a in /usr/lib.   usage: sh /build/relink.sh [OUTPUT]
set -eu
find $obj -name '*.o' | sort > /tmp/objects
ghc -o "\${1:-/build/firmiana-relinked}" -threaded -rtsopts '-with-rtsopts=-N -qg -A64m -ki256k' \\
  -static -optl-static -optl-pthread -package-db $db -hide-all-packages \\
  $ids \\
  \$(cat /tmp/objects) /build/sendfile64.o
strip "\${1:-/build/firmiana-relinked}"
SH
close $s;
system('cp', '/build/src/scripts/Containerfile.static', '/build/Containerfile.static') == 0 or die;
system("cd / && find '" . substr($obj, 1) . "' -name '*.o' > /tmp/kit && printf '%s\\n' build/relink.sh build/sendfile64.o build/Containerfile.static build/cabal/store >> /tmp/kit && tar -czf /build/out/firmiana-relink.tar.gz -T /tmp/kit") == 0 or die "tar failed\n";
print "relink kit: ", -s '/build/out/firmiana-relink.tar.gz', " bytes\n";
