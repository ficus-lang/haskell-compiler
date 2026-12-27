{-# OPTIONS_GHC -Wall #-}
{-# LANGUAGE BangPatterns #-}
module Firmiana.Mono.CGen.Pieces
  ( Piece(..)
  , Words
  , noWords
  , pack
  , wordsOf
  , kept
  , digest
  , CText(..)
  , builder
  )
  where


-- CS-3 (docs/notes/CS-3.md): the generated C while it is made, and what it uses.
--
-- The lines of a finished function are packed: UTF-8 bytes instead of a list of lines (95 MB of C for the compiler itself, 2 GB and
-- more as Haskell strings; not as ByteStrings, whose pinned buffers took 1.5 GB for the many small pieces). A line that Firmiana.Mono.CGen.Program still replaces or leaves out stays a line (`Loose`).
--
-- Which runtime files a program needs is decided by some 70 searches for a text such as `fmn_task_` in the C. They read a DIGEST
-- instead, which is made once, when the lines are packed. The digest of a text has
--
--   * every word that starts with `fmn_` or `FMN_`, from there to the end of the identifier and the "();" after it, each once and with
--     every number written 0;
--   * every whole line with `fmn_ffi`, `fmn_io_`, `fmn_fs_` or `fmn_browser_start`, in order.
--
-- So a search in the digest gives what the search in the text gives, for a search text of one of two kinds: `fmn_` or `FMN_`, then
-- letters and underscores (no digit, no second `fmn_`), then nothing or the start of `();`; or any part of a line that has one of the
-- four names above in it. NEW SEARCHES MUST BE OF THESE KINDS.


import qualified Data.ByteString.Builder as B
import Data.Char (isAlphaNum, isDigit)
import qualified Data.List as List
import qualified Data.Set as Set

import qualified Firmiana.TextScan as TextScan
import qualified String as S


data Piece
  = Packed !S.String [String]   -- lines with their ends; the whole lines of the digest
  | Loose String                     -- one line, without its end


type Words = Set.Set String


noWords :: Words
noWords =
  Set.empty


-- | lines as one piece, and the words known so far with those of the lines
pack :: Words -> [String] -> (Piece, Words)
pack known ls =
  let text = unlines ls
      !bytes = S.fromChars text
      !found = wordsOf known text
      !whole = kept text
  in
  (Packed bytes whole, found)


-- | the words of a text, added to those known
wordsOf :: Words -> String -> Words
wordsOf known text =
  List.foldl' add (List.foldl' add known (starting "fmn_" text)) (starting "FMN_" text)
  where
    add ws w = if Set.member w ws then ws else Set.insert w ws


starting :: String -> String -> [String]
starting start text =
  map (\rest -> start ++ word rest) (TextScan.after start text)


word :: String -> String
word s =
  case s of
    c : rest
      | isDigit c -> '0' : word (dropWhile isDigit rest)
      | c == '_' || (c <= 'z' && isAlphaNum c) -> c : word rest     -- the ASCII ones
    _ -> closing (3 :: Int) s
  where
    -- CS-9: `takeWhile (`elem` "();") (take 3 s)`, which makes a list of the whole text where a String is not a list (t5)
    closing n t =
      case t of
        c : rest | n > 0 && (c == '(' || c == ')' || c == ';') -> c : closing (n - 1) rest
        _ -> []


-- | the lines that the digest has whole
kept :: String -> [String]
kept text =
  if hasWhole text
    then let !ls = [ l | l <- lines text, hasWhole l ] in ls
    else []
  where
    -- CS-9: `fmn_ffi`, `fmn_io_`, `fmn_fs_` and `fmn_browser_start` in one search
    hasWhole t = any (\rest -> any (`List.isPrefixOf` rest) [ "ffi", "io_", "fs_", "browser_start" ]) (TextScan.after "fmn_" t)


digest :: Words -> [String] -> String
digest ws wholeLines =
  unlines (wholeLines ++ Set.toList ws)



-- THE C TEXT


data CText =
  CText
    { ctHead :: String       -- the defines and the runtime files
    , ctBody :: [Piece]
    , ctDigest :: String     -- the head, and the digest of the body: for the searches after the generation (the refusals)
    }


builder :: CText -> B.Builder
builder (CText top body _) =
  B.stringUtf8 top <> foldMap piece body
  where
    piece p =
      case p of
        Packed bytes _ -> S.toBuilder bytes
        Loose l -> B.stringUtf8 l <> B.char7 '\n'
