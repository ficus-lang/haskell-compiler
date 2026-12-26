{-# OPTIONS_GHC -Wall #-}
{-# LANGUAGE BangPatterns #-}
module Firmiana.Mono.CGen.Items
  ( Item(..)
  , Kind(..)
  , items
  , shared
  , usable
  )
  where


-- CS-2 (docs/notes/CS-2.md): a text of C, cut into its top level items, for the division into several files (Firmiana.Mono.CGen.Split).
--
-- This is no C parser. It reads what the generator writes and what the files of runtime/ hold, by their style:
--
--   * an item starts in column 0; a line that starts with a blank, `}` or `#` is no item (a directive goes to the end of its lines);
--   * a function ends in the line it starts in, or at the first `}` in column 0; everything else ends at a `;` outside of brackets;
--   * a line that starts with a macro call `FMN_X(..)` is no item; a declaration that starts with a macro (FMN_PS_INLINE) is static.
--
-- A text that ends inside an item is Nothing: the program is then compiled as one file.
--
-- Places are bytes. The text of a large program is 100 MB, so the loops go over Ints (`S.byteAt`), and no list of characters is made.


import qualified Data.Set as Set

import qualified String as S


data Kind
  = Raw          -- blank lines, comments, directives, macro calls
  | Declares     -- types, `extern` declarations, assertions
  | Prototype    -- of a function
  | Function     -- with its body
  | Variable     -- one declaration of one or more variables
  deriving (Eq)


data Item =
  Item
    { itKind :: !Kind
    , itText :: !S.String        -- with its last newline, and the comment lines above it
    , itStart :: !Int            -- in itText: where the declaration starts
    , itHead :: !Int             -- in itText: the `{` of a function's body
    , itStatic :: !Bool          -- starts with `static`, or with a macro
    , itConst :: !Bool           -- a static that is never written; but not an fmn_code (closures are compared by the address of theirs)
    , itInline :: !Bool          -- a function marked `inline`, or by a macro
    , itName :: !S.String        -- of a function, or of the last variable
    , itUses :: Set.Set S.String -- the names in it that the program may define (`usable`)
    }



-- ITEMS


items :: S.String -> Maybe [Item]
items text =
  go 0 0 []
  where
    end = S.size text

    -- `from`: the start of the comment lines above this place that belong to the next item, or this place
    go !from !at acc
      | at >= end = Just (reverse (raw from at acc))
      | c == 10 = go (at + 1) (at + 1) (raw from (at + 1) acc)
      | isBlank c || c == 125 = line
      | c == 35 = let to = directive text at in go to to (raw from to acc)
      | c == 47 = let to = afterLine text (skipSlash text at) in go from to acc
      | isMacroCall text at = line
      | S.startsWith externC (S.slice text at (min end (at + 10))) = line
      | otherwise =
          case item text from at of
            Nothing -> Nothing
            Just (it, to) -> go to to (it : acc)
      where
        c = S.byteAt text at
        line = let to = nextLine text at in go to to (raw from to acc)

    raw from to acc =
      if from >= to then acc else Item Raw (S.slice text from to) 0 0 False False False S.empty Set.empty : acc


externC :: S.String
externC = S.fromChars "extern \"C\""


-- | the item that starts at `at`, and the place after it: the end of its line, or the next declaration in the same line
item :: S.String -> Int -> Int -> Maybe (Item, Int)
item text from at =
  let
    word1 = wordEnd text at
    first = S.slice text at word1
    static = first == wStatic || S.startsWith wMacro first
    declares = Set.member first declarers
    Found kind headAt to nameFrom nameTo uses = scan text word1 at word1
    kind' = if declares && kind /= Function then Declares else kind
    word2 = skipBlanks text word1
    second = S.slice text word2 (wordEnd text word2)
    word3 = skipBlanks text (wordEnd text word2)
    third = S.slice text word3 (wordEnd text word3)
    end = restOfLine text to
  in
  if to < 0 then Nothing else
    Just ( Item kind' (S.slice text from end) (at - from) (headAt - from) static (first == wStatic && second == wConst && third /= wCode && constant text word2 nameFrom)
             (kind == Function && (S.startsWith wMacro first || marked text at headAt)) (S.slice text nameFrom nameTo) uses
         , end )


-- | is one of the words of a function's head `inline`?
marked :: S.String -> Int -> Int -> Bool
marked text i to
  | i >= to = False
  | isLetter (S.byteAt text i) = let j = wordEnd text i in S.slice text i j == wInline || marked text j to
  | otherwise = marked text (i + 1) to


-- | `static const T x`, or `static const T *const x`; the pointer in `static const T *x` can be written
constant :: S.String -> Int -> Int -> Bool
constant text from nameFrom =
  star < 0 || star >= nameFrom || S.slice text (max from (before - 5)) before == wConst
  where
    star = S.findByte text from 42
    before = blanksBefore nameFrom
    blanksBefore i = if i > from && isBlank (S.byteAt text (i - 1)) then blanksBefore (i - 1) else i


declarers :: Set.Set S.String
declarers =
  Set.fromList (map S.fromChars [ "typedef", "struct", "union", "enum", "extern", "_Static_assert" ])


wStatic, wInline, wConst, wCode, wMacro, wAttribute :: S.String
wStatic = S.fromChars "static"
wConst = S.fromChars "const"
wInline = S.fromChars "inline"
wCode = S.fromChars "fmn_code"
wMacro = S.fromChars "FMN_"
wAttribute = S.fromChars "__attribute__"



-- ONE ITEM


-- the kind; the `{` of the body; the place after the item, -1: the text ends in it; the name; the names in it
data Found = Found !Kind !Int !Int !Int !Int (Set.Set S.String)


-- | from a place outside of brackets to the end of the item; the name so far
scan :: S.String -> Int -> Int -> Int -> Found
scan text start nameFrom0 nameTo0 =
  go start (0 :: Int) False False False nameFrom0 nameTo0 Set.empty
  where
    -- isFn: a `(` that is no function pointer's came before any `=`; named: the name is known; set: after the `=`
    go !i !depth !isFn !named !set !nf !nt !uses
      | c < 0 = Found Raw 0 (-1) 0 0 uses
      | c == 34 || c == 39 = go (skipLiteral text c (i + 1)) depth isFn named set nf nt uses
      | c == 47 = go (skipSlash text i) depth isFn named set nf nt uses
      | isLetter c =
          let j = wordEnd text i
              w = S.slice text i j
          in
          if depth == 0 && not set && not named
            then
              if w == wAttribute then go (skipGroup text (skipBlanks text j)) depth isFn named set nf nt uses
              else if S.startsWith wMacro w then go j depth isFn named set nf nt uses
              else go j depth isFn named set i j uses
            else go j depth isFn named set nf nt (use text i j uses)
      | c == 40 && depth == 0 && not set && not named =
          let j = skipBlanks text (i + 1) in
          if S.byteAt text j == 42
            then let k = skipStars text j in go (skipGroup text i) depth isFn True set k (wordEnd text k) uses      -- a pointer to a function
            else go (i + 1) 1 True True set nf nt uses
      | c == 123 && depth == 0 && isFn && not set =
          let (to, uses') = body text i uses in Found Function i to nf nt uses'
      | c == 40 || c == 91 || c == 123 = go (i + 1) (depth + 1) isFn (named || (c == 91 && depth == 0)) set nf nt uses
      | c == 41 || c == 93 || c == 125 = go (i + 1) (depth - 1) isFn named set nf nt uses
      | c == 61 && depth == 0 = go (i + 1) depth isFn True True nf nt uses
      | isDigit c = go (wordEnd text i) depth isFn named set nf nt uses
      | c == 44 && depth == 0 = go (i + 1) depth isFn False False nf nt uses
      | c == 59 && depth == 0 = Found (if isFn then Prototype else Variable) i (i + 1) nf nt uses
      | c == 35 && S.byteAt text (i - 1) == 10 = go (directive text i) depth isFn named set nf nt uses
      | otherwise = go (i + 1) depth isFn named set nf nt uses
      where
        c = S.byteAt text i


-- | the body of a function, from its `{`: the place after it, and the names in it
body :: S.String -> Int -> Set.Set S.String -> (Int, Set.Set S.String)
body text start uses0 =
  go start (0 :: Int) uses0
  where
    -- `depth`: the open brackets in the first line; -1 after it
    go !i !depth !uses
      | c < 0 = (-1, uses)
      | isLetter c =
          let j = wordEnd text i in go j depth (if isName text i j && not (isMember (S.byteAt text (i - 1))) then Set.insert (S.slice text i j) uses else uses)
      | c == 10 = if S.byteAt text (i + 1) == 125 then (i + 2, uses) else go (i + 1) (-1) uses
      | c == 34 || c == 39 = go (skipLiteral text c (i + 1)) depth uses
      | c == 47 = go (skipSlash text i) depth uses
      | isDigit c = go (wordEnd text i) depth uses                         -- INT64_C(1), 0x1fu, 1e5: no name starts in them
      | depth < 0 = go (i + 1) depth uses
      | c == 125 && depth == 1 = (i + 1, uses)
      | c == 123 = go (i + 1) (depth + 1) uses
      | c == 125 = go (i + 1) (depth - 1) uses
      | otherwise = go (i + 1) depth uses
      where
        c = S.byteAt text i

    isMember before = before == 46 || before == 62     -- x.f0, x->f0


use :: S.String -> Int -> Int -> Set.Set S.String -> Set.Set S.String
use text i j uses =
  if isName text i j then Set.insert (S.slice text i j) uses else uses


-- | may the generator have given this name to a function or a variable of the program? f12_x, g12_x, val12_x, entry12, code12, clo12,
-- cte_o12, fmn_x12: most names in a function are its own, and are not looked up. A name of another kind (`usable`) is declared in all files
isName :: S.String -> Int -> Int -> Bool
isName text i j
  | c == 102 = (isDigit next || next == 109) && digitIn text (i + 1) j
  | c == 103 = isDigit next
  | c == 99 = (next == 111 || next == 108 || next == 116) && digitIn text (i + 2) j
  | c == 101 = next == 110 && digitIn text (i + 2) j
  | c == 118 = next == 97 && digitIn text (i + 2) j
  | otherwise = False
  where
    c = S.byteAt text i
    next = S.byteAt text (i + 1)


digitIn :: S.String -> Int -> Int -> Bool
digitIn text i j =
  i < j && (isDigit (S.byteAt text i) || digitIn text (i + 1) j)


-- | can `itUses` have this name?
usable :: S.String -> Bool
usable name =
  isName name 0 (S.size name)



-- SKIPPING


isBlank, isDigit, isLetter :: Int -> Bool
isBlank c = c == 32 || c == 9 || c == 13
isDigit c = c >= 48 && c <= 57
isLetter c = (c >= 97 && c <= 122) || c == 95 || (c >= 65 && c <= 90)


wordEnd :: S.String -> Int -> Int
wordEnd text i =
  let c = S.byteAt text i in
  if isLetter c || isDigit c then wordEnd text (i + 1) else i


skipBlanks :: S.String -> Int -> Int
skipBlanks text i =
  let c = S.byteAt text i in
  if isBlank c || c == 10 then skipBlanks text (i + 1) else i


skipStars :: S.String -> Int -> Int
skipStars text i =
  let c = S.byteAt text i in
  if c == 42 || isBlank c then skipStars text (i + 1) else i


-- | after the literal that starts before `i`; a literal ends in its line (an apostrophe in a comment of a directive)
skipLiteral :: S.String -> Int -> Int -> Int
skipLiteral text quote i
  | c == quote = i + 1
  | c < 0 || c == 10 = i
  | c == 92 = skipLiteral text quote (i + 2)
  | otherwise = skipLiteral text quote (i + 1)
  where
    c = S.byteAt text i


-- | after the comment that starts at `i`, or after the `/`
skipSlash :: S.String -> Int -> Int
skipSlash text i
  | next == 42 = comment (i + 2)
  | next == 47 = lineEnd text i
  | otherwise = i + 1
  where
    next = S.byteAt text (i + 1)
    comment k =
      let star = S.findByte text k 42 in
      if star < 0 then S.size text else if S.byteAt text (star + 1) == 47 then star + 2 else comment (star + 1)


-- | after the `(..)` at `i`
skipGroup :: S.String -> Int -> Int
skipGroup text start =
  go start (0 :: Int)
  where
    go i depth
      | c < 0 = i
      | c == 40 = go (i + 1) (depth + 1)
      | c == 41 = if depth <= 1 then i + 1 else go (i + 1) (depth - 1)
      | c == 34 || c == 39 = go (skipLiteral text c (i + 1)) depth
      | otherwise = go (i + 1) depth
      where
        c = S.byteAt text i


-- | the end of the line, at its newline
lineEnd :: S.String -> Int -> Int
lineEnd text i =
  let to = S.findByte text i 10 in if to < 0 then S.size text else to


nextLine :: S.String -> Int -> Int
nextLine text i =
  min (S.size text) (lineEnd text i + 1)


-- | after a directive: its line, the lines that a backslash adds, and a comment that goes on
directive :: S.String -> Int -> Int
directive text i
  | c < 0 = i
  | c == 10 = i + 1
  | c == 92 && S.byteAt text (i + 1) == 10 = directive text (i + 2)
  | c == 34 = directive text (skipLiteral text c (i + 1))
  | c == 47 = directive text (skipSlash text i)
  | otherwise = directive text (i + 1)
  where
    c = S.byteAt text i


-- | after a comment: the next line, when nothing else is in this one
afterLine :: S.String -> Int -> Int
afterLine text i
  | isBlank c = afterLine text (i + 1)
  | c == 10 = i + 1
  | otherwise = i
  where
    c = S.byteAt text i


-- | after an item: the next line (with a comment before its end), or the next declaration in this line
restOfLine :: S.String -> Int -> Int
restOfLine text i
  | isBlank c = restOfLine text (i + 1)
  | c == 10 = i + 1
  | c == 47 = restOfLine text (skipSlash text i)
  | otherwise = i
  where
    c = S.byteAt text i


-- | FMN_NAME(..) alone in its line (its definition may take several items)
isMacroCall :: S.String -> Int -> Bool
isMacroCall text at =
  S.byteAt text at == 70 && S.startsWith wMacro (S.slice text at (min (S.size text) (at + 4))) && S.byteAt text j == 40
  && S.byteAt text (after (skipGroup text j)) /= 123
  where
    j = wordEnd text at
    after i = if isBlank (S.byteAt text i) then after (i + 1) else i



-- VARIABLES


-- | the declaration of a variable without `static`: as a definition, and without its values, to follow `extern`
shared :: Item -> (S.String, [S.String])
shared it =
  (S.slice text start (S.size text), declared start start 0 False)
  where
    text = itText it
    start = if itStatic it then skipBlanks text (wordEnd text (itStart it)) else itStart it

    -- `from`: the start of what is taken; `set`: inside a value
    declared !from !i !depth !set
      | c < 0 = [ S.slice text from i | not set ]
      | c == 34 || c == 39 = declared from (skipLiteral text c (i + 1)) depth set
      | c == 47 = declared from (skipSlash text i) depth set
      | c == 40 || c == 91 || c == 123 = declared from (i + 1) (depth + 1) set
      | c == 41 || c == 93 || c == 125 = declared from (i + 1) (depth - 1) set
      | c == 61 && depth == (0 :: Int) && not set = S.slice text from i : declared i (i + 1) depth True
      | c == 44 && depth == 0 && set = declared i (i + 1) depth False
      | c == 59 && depth == 0 = [ S.slice text from i | not set ] ++ [ semicolon ]
      | otherwise = declared from (i + 1) depth set
      where
        c = S.byteAt text i


semicolon :: S.String
semicolon = S.fromChars ";\n"
