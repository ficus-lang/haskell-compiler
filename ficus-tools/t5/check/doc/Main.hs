{-# LANGUAGE OverloadedStrings #-}
-- The program for Kernel.Doc (T5-K2): documents as the compiler writes them, and many made from numbers, at several widths, with
-- and without colors. Translated completely; its output must be that of ansi-wl-pprint, byte for byte.
module Main (main) where

import Control.Monad (forM_)
import qualified Data.List as List
import qualified System.Console.ANSI.Types as Ansi
import System.Environment (getArgs)
import System.IO (stderr, stdout)
import Text.PrettyPrint.ANSI.Leijen ((<+>))
import qualified Text.PrettyPrint.ANSI.Leijen as P


main :: IO ()
main =
  do  args <- getArgs
      case args of
        ["written"] -> forM_ (zip [1 :: Int ..] written) everyWidth
        ["random", from, to] -> forM_ [number from .. number to] (\n -> everyWidth (n, fst (made 5 (next (n * 7919)))))
        ["pieces"] -> forM_ (zip [1 :: Int ..] written) (\(n, doc) -> putStrLn (show n ++ concatMap (' ' :) (piece (P.renderPretty 1 30 doc))))
        ["streams"] -> P.displayIO stdout (P.renderPretty 1 80 (P.vcat written)) >> P.displayIO stderr (P.renderPretty 1 20 (P.vcat written))
        ["long", size] -> long (number size)
        _ -> putStrLn "usage"


number :: String -> Int
number digits =
  List.foldl' (\n c -> n * 10 + fromEnum c - 48) 0 digits


everyWidth :: (Int, P.Doc) -> IO ()
everyWidth (n, doc) =
  do  putStrLn ("=== " ++ show n)
      forM_ [1, 7, 13, 20, 33, 80, 0, -3, div maxBound 2] $ \width ->
        do  putStrLn ("--- " ++ show width)
            putStrLn (P.displayS (P.renderPretty 1 width doc) "|")
            putStrLn (P.displayS (P.renderPretty 1 width (P.plain doc)) "|")


-- as the compiler writes them

written :: [P.Doc]
written =
  [ P.empty, "", "λ 日本語 😀", P.vcat [], P.hsep [], P.fillSep [], P.cat [], P.sep [], P.hcat []
  , stack [reflow lorem, P.indent 4 (P.dullyellow "add : Int -> Int -> Int"), reflow lorem]
  , P.fillSep (P.underline "Hint" <> ":" : map P.text (words lorem))
  , P.fillSep (map (P.green . P.text) (words lorem))
  , P.cyan (P.vcat ["a", P.underline (P.vcat ["b", P.red "c", "d"]), "e"]) <> "f"
  , P.underline (P.underline "a" <> P.plain (P.red "b") <> "c") <> "d"
  , P.hang 4 (P.sep ["if", P.align (P.sep ["condition", "other"]), P.hang 2 (P.cat ["then", P.blue "x", "else"])])
  , P.hang 4 (P.sep ["function", record, record, P.hang 4 (P.sep ["{", record, "}"])])
  , record, "x = " <> record, P.indent 2 (record <+> record), P.align record
  , P.vcat [P.fill 12 "--output" <> "the file", P.fill 4 "--optimize" <> "more", P.fill 12 (P.red "λλ") <> P.align (reflow lorem), P.fill 3 (P.vcat ["a", "b"]) <> "|"]
  , P.indent 0 "a" <> P.indent (-2) (P.vcat ["b", "c"]) <> P.hang (-3) (P.vcat ["d", "e"])
  , P.black "a" <> P.magenta "b" <> P.yellow "c" <> P.dullred "d" <> P.dullcyan "e" <> P.cyan P.empty
  , P.vcat (List.intersperse "|     |" (map (\name -> "|    " <> P.dullyellow name) ["one", "two", "three"]))
  , mconcat ["a", P.sep ["b", mempty, "c"]]
  ]


lorem :: String
lorem =
  "I cannot find a `lenght` variable: these names seem close though, so it may be a typo of one, or the import is missing?"


stack :: [P.Doc] -> P.Doc
stack docs =
  P.vcat (List.intersperse "" docs)


reflow :: String -> P.Doc
reflow paragraph =
  P.fillSep (map P.text (words paragraph))


record :: P.Doc
record =
  P.sep [P.cat ["{ " <> P.hang 4 (P.sep ["name" <+> ":", "String"]), ", " <> P.hang 4 (P.sep [P.dullyellow "position" <+> ":", P.align (P.cat ["( Int", ", Float", ")"])])], "}"]



-- from numbers

next :: Int -> Int
next seed =
  (seed * 1103515245 + 12345) `mod` 2147483648


choose :: Int -> Int -> (Int, Int)
choose n seed =
  ((seed `div` 1024) `mod` n, next seed)


-- at most `depth` deep
made :: Int -> Int -> (P.Doc, Int)
made depth seed =
  let
    (which, s1) = choose (if depth <= 0 then 3 else 22) seed
    (size, s2) = choose 9 s1
    (doc, s3) = made (depth - 1) s2
    (docs, s4) = several depth (size `mod` 5) s2
  in
  case which of
    0 -> (P.text (List.take size "word λx-yz"), s2)
    1 -> (P.text (List.take (size + 1) "abcdefghijk"), s2)
    2 -> (if size < 2 then P.empty else "x", s2)
    3 -> (P.hsep docs, s4)
    4 -> (P.hcat docs, s4)
    5 -> (P.vcat docs, s4)
    6 -> (P.cat docs, s4)
    7 -> (P.sep docs, s4)
    8 -> (P.sep docs, s4)
    9 -> (P.fillSep docs, s4)
    10 -> (P.fillSep (docs ++ docs), s4)
    11 -> (P.align doc, s3)
    12 -> (P.hang (size - 2) doc, s3)
    13 -> (P.indent (size - 2) doc, s3)
    14 -> (P.fill (size * 2) doc <> "!", s3)
    15 -> (P.red doc, s3)
    16 -> (P.dullcyan doc, s3)
    17 -> (P.underline doc, s3)
    18 -> (P.plain doc <> "p", s3)
    19 -> (doc <+> doc, s3)
    20 -> (P.hang 4 (P.sep ("f" : docs)), s4)
    _ -> (P.cat [P.green doc, doc], s3)


several :: Int -> Int -> Int -> ([P.Doc], Int)
several depth n seed =
  if n <= 0 then ([], seed)
  else
    let
      (doc, s1) = made (depth - 1) seed
      (docs, s2) = several depth (n - 1) s1
    in
    (doc : docs, s2)



-- the pieces of a SimpleDoc, as Reporting.Doc reads them for --report=json

piece :: P.SimpleDoc -> [String]
piece simple =
  case simple of
    P.SFail -> ["FAIL"]
    P.SEmpty -> ["end"]
    P.SChar char rest -> ("char" ++ show char) : piece rest
    P.SText size string rest -> ("text" ++ show size ++ show string) : piece rest
    P.SLine n rest -> ("line" ++ show n) : piece rest
    P.SSGR sgrs rest -> concatMap sgr sgrs : piece rest


sgr :: Ansi.SGR -> String
sgr s =
  case s of
    Ansi.Reset -> "<reset>"
    Ansi.SetUnderlining Ansi.SingleUnderline -> "<underline>"
    Ansi.SetColor Ansi.Foreground Ansi.Vivid color -> "<vivid " ++ colorName color ++ ">"
    Ansi.SetColor Ansi.Foreground Ansi.Dull color -> "<dull " ++ colorName color ++ ">"
    _ -> "<other>"


colorName :: Ansi.Color -> String
colorName color =
  case color of
    Ansi.Black -> "black"
    Ansi.Red -> "red"
    Ansi.Green -> "green"
    Ansi.Yellow -> "yellow"
    Ansi.Blue -> "blue"
    Ansi.Magenta -> "magenta"
    Ansi.Cyan -> "cyan"
    Ansi.White -> "white"


-- as long as a big report: no deep recursion, and no more than linear
long :: Int -> IO ()
long n =
  do  let doc = P.vcat (map (\i -> P.indent 2 (P.red (P.text (show i)) <+> record)) [1 .. n])
          line = P.fillSep (map (\i -> P.text (show i)) [1 .. n])
      putStrLn (show (hash (P.displayS (P.renderPretty 1 80 doc) "")))
      putStrLn (show (hash (P.displayS (P.renderPretty 1 (div maxBound 2) (P.plain doc)) "")))
      putStrLn (show (hash (P.displayS (P.renderPretty 1 80 line) "")))
      putStrLn (show (hash (P.displayS (P.renderPretty 1 (div maxBound 2) (P.plain line)) "")))
      putStrLn (show (hash (P.displayS (P.renderPretty 1 80 (P.sep (map (\i -> P.text (show i)) [1 .. n]))) "")))


hash :: String -> Int
hash string =
  List.foldl' (\h c -> (h * 31 + fromEnum c) `mod` 1000000007) 7 string
