{-# OPTIONS_GHC -Wall -fno-warn-unused-do-bind #-}
{-# LANGUAGE BangPatterns, ExtendedLiterals, MagicHash #-}
module Parse.Extern
  ( externDecl
  )
  where


-- Ficus (FFI-a1, docs/FFI-DESIGN.md FFI-D1): `extern "symbol" name : Type` in a .fic module.
-- FFI-e1 (FFI-D6): `extern task "symbol" name : A -> Task E V` binds the synchronous task form (AST.ExternTask).
-- FFI-e2: `extern task async "symbol" name : A -> Task E V` binds the asynchronous form (AST.ExternTask.asyncBody).
--
-- `extern` is a contextual keyword: only at the start of a declaration and followed (on the same line) by a double quote. Anything
-- else fails without consuming input, so the ordinary declaration parsers run and `extern = 5` stays a definition. A .elm module
-- never reaches this parser (Parse.Module), so it gets Elm's own error for the line.


import GHC.Exts (Int(I#))
import GHC.Prim
import GHC.Word (Word8(..))

import qualified AST.Extern as Extern
import qualified AST.ExternTask as ExternTask
import qualified AST.Prim.Name as N
import qualified AST.Source as Src
import qualified Parse.Declaration as Decl
import qualified Parse.Space as Space
import qualified Parse.Type as Type
import qualified Parse.Variable as Var
import Parse.Primitives (Parser, addLocation, specialize, word1)
import qualified Parse.Primitives as P
import qualified Reporting.Annotation as A
import qualified Reporting.Error.Syntax as E


externDecl :: Maybe Src.Comment -> A.Position -> Space.Parser E.Decl Decl.Decl
externDecl maybeDocs start =
  specialize E.DeclExtern $
    do  (form, sym, symRegion) <- symbolPart
        Space.chompAndCheckIndent E.ExternSpace E.ExternIndent
        name <- addLocation (Var.lower N.fromAddr E.ExternName)
        Space.chompAndCheckIndent E.ExternSpace E.ExternIndent
        word1 0x3A#Word8 {-:-} E.ExternColon
        Space.chompAndCheckIndent E.ExternSpace E.ExternIndent
        (tipe, end) <- specialize (E.ExternType (A.toValue name)) Type.expression
        let body = case form of { 2 -> ExternTask.asyncBody symRegion sym; 1 -> ExternTask.sourceBody symRegion sym; _ -> Extern.sourceBody symRegion sym }
        let value = Src.Value name [] body (Just tipe)
        return (Decl.Value maybeDocs (A.at start end value), end)


-- `extern`, spaces and `"symbol"`: nothing is consumed unless the double quote follows the keyword; then the symbol must be a C
-- identifier and end with a double quote. FFI-e1: `extern task "symbol"` (the word `task` and spaces between them) is the task form
-- (1); FFI-e2: `extern task async "symbol"` the asynchronous one (2); 0 is a pure extern.
symbolPart :: Parser E.Extern (Int, String, A.Region)
symbolPart =
  P.Parser $ \_ (P.State pos end indent cur) cok _ cerr eerr ->
    let
      avail = I# (minusAddr# end pos)
      byteAt (I# i) = W8# (indexWord8OffAddr# pos i)
      isKeyword = avail >= 7 && map byteAt [0 .. 5] == map (fromIntegral . fromEnum) "extern"
      spacesEnd i = if i < avail && byteAt i == 0x20 then spacesEnd (i + 1) else i
      afterKw = spacesEnd 6
      isTask = afterKw > 6 && avail >= afterKw + 5 && map byteAt [afterKw .. afterKw + 3] == map (fromIntegral . fromEnum) "task"
                 && byteAt (afterKw + 4) == 0x20
      afterTask = spacesEnd (afterKw + 4)
      isAsync = isTask && avail >= afterTask + 6 && map byteAt [afterTask .. afterTask + 4] == map (fromIntegral . fromEnum) "async"
                  && byteAt (afterTask + 5) == 0x20
      quoteAt = if isAsync then spacesEnd (afterTask + 5) else if isTask then afterTask else afterKw
      isIdStart w = (w >= 0x61 && w <= 0x7A) || (w >= 0x41 && w <= 0x5A) || w == 0x5F
      isIdChar w = isIdStart w || (w >= 0x30 && w <= 0x39)
      idEnd i = if i < avail && isIdChar (byteAt i) then idEnd (i + 1) else i
      colAt i = P.slide cur (wordToWord64# (int2Word# (unI i)))
      unI (I# i) = i
    in
    if not isKeyword || afterKw == 6 || quoteAt >= avail || byteAt quoteAt /= 0x22 then
      eerr cur E.ExternSymbol
    else
      let
        symStart = quoteAt + 1
        symEnd = idEnd symStart
        sym = map (toEnum . fromIntegral . byteAt) [symStart .. symEnd - 1]
      in
      if symEnd == symStart || not (isIdStart (byteAt symStart)) || symEnd >= avail || byteAt symEnd /= 0x22 then
        cerr (colAt (if symEnd == symStart then symStart else symEnd)) E.ExternSymbol
      else
        let
          !(I# off) = symEnd + 1
          !newState = P.State (plusAddr# pos off) end indent (colAt (symEnd + 1))
          region = A.Region (colAt quoteAt) (colAt (symEnd + 1))
        in
        cok (if isAsync then 2 else if isTask then 1 else 0 :: Int, sym, region) newState
