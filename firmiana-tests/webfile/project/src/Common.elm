port module Common exposing (describe, hex, say)

{-| WEB-file test cases (firmiana-tests/webfile/run.py): Browser.element programs that print each result on the port `out`, then
"done". The driver (drive.mjs) answers File.Select's inputs with fixed jsdom Files, fires "change" on the view's file inputs, and
prints each download (the link's name, target and the Blob's bytes).
-}

import Bytes exposing (Bytes)
import Bytes.Decode as BD
import File exposing (File)
import Time


port out : String -> Cmd msg


{-| `out` for the other modules (a port named from another module has no definition in a C build before FIX-ports)
-}
say : String -> Cmd msg
say text =
    out text


describe : File -> String
describe f =
    String.join " | "
        [ File.name f, File.mime f, String.fromInt (File.size f), String.fromInt (Time.posixToMillis (File.lastModified f)), Debug.toString f ]


hex : Bytes -> String
hex b =
    let
        step ( n, acc ) =
            if n <= 0 then
                BD.succeed (BD.Done (String.join " " (List.reverse acc)))

            else
                BD.map (\x -> BD.Loop ( n - 1, String.fromInt x :: acc )) BD.unsignedInt8
    in
    BD.decode (BD.loop ( Bytes.width b, [] ) step) b |> Maybe.withDefault "?"
