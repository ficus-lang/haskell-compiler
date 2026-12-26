#!/usr/bin/env python3
"""builder_loop.py PROJECT -- PG-MEASURE experiment: in PROJECT/src/Kernel/Builder.fmn (a copy of the translated sources, never
firmiana-tools/t5/kernel itself) replaces the pair write/writeLater, which call each other in tail position, by one function that
calls itself in tail position. gcc turns the mutual tail calls into jumps (sibling calls); clang for wasm32 cannot without
-mtail-call, so writing a long Builder (an artifacts file) nested one wasm frame pair per piece: 87,000 pairs, more than 16 MB of
wasm stack, where browsers give about 1 MB. Firmiana compiles a self tail call to a loop, so the new `write` needs no stack.
Proposed for firmiana-tools/t5/kernel/Kernel/Builder.fmn (the result of write is the same)."""
import re, sys

NEW = '''write : Builder -> List Builder -> Vector Word8 -> Vector Word8
write builder later bytes =
    case builder of
        Append first second ->
            write first (second :: later) bytes

        _ ->
            let
                written =
                    case builder of
                        Text string ->
                            Vector.append bytes (textBytes string)

                        Bytes more ->
                            Vector.append bytes (Kernel.ByteString.toVector more)

                        Number width n ->
                            writeNumber width n bytes

                        _ ->
                            bytes
            in
            case later of
                [] ->
                    written

                next :: rest ->
                    write next rest written


'''

path = sys.argv[1] + "/src/Kernel/Builder.fmn"
text = open(path).read()
start = text.index("write : Builder -> List Builder -> Vector Word8 -> Vector Word8")
end = text.index("writeNumber : ")
old = text[start:end]
assert "writeLater later bytes =" in old, "write/writeLater not found as expected"
open(path, "w").write(text[:start] + NEW + text[end:])
print("Builder.fmn: write is self tail recursive (%d -> %d bytes)" % (len(old), len(NEW)))
