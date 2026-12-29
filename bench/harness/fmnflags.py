"""fmnflags.py -- the C flags of Firmiana's own C where the harness compiles it itself: those of `fmn make --optimize`
(terminal/src/Native.hs ccFlags and devCcFlags, CcFlags.hs, NativePopcnt.hs). test_fmnflags.py reads those sources and
fails when this file differs.

-fno-strict-aliasing: the generated C and the runtime give one object two struct types, so gcc and clang at -O2 must not
assume that accesses through different types are of different objects (ALIAS-1; without it gcc -O2 can make a program that
crashes). Hand-written C is compiled without it."""
import os

STD = ["-std=c99"]
FP = ["-ffp-contract=off", "-fno-math-errno"]
NO_ALIAS = "-fno-strict-aliasing"
OPTIMIZED = ["-O2", NO_ALIAS]
DEV = ["-O0"]     # a development build, after STD and FP
POPCNT = "-mpopcnt"


def popcnt(cc):
    """-mpopcnt for gcc and clang (the harness runs on x86-64 only), not for TinyC"""
    return [] if os.path.basename(cc).startswith("tcc") else [POPCNT]


def optimized(cc):
    """all the flags of an optimized build by the C compiler `cc`"""
    return STD + FP + OPTIMIZED + popcnt(cc)
