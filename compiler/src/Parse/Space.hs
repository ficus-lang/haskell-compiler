{-# LANGUAGE BangPatterns, UnboxedTuples, UnliftedDatatypes #-}
module Parse.Space
  ( Parser
  --
  , chomp
  , chompAndCheckIndent
  --
  , checkIndent
  , checkAligned
  , checkFreshLine
  --
  , docComment
  )
  where


import GHC.Base (UnliftedType)

import qualified AST.Source as Src
import Parse.Primitives (Cursor, Indent, slide, newline, ltAddr, leAddr, notLtAddr, eqIndex)
import qualified Parse.Primitives as P
import qualified Reporting.Annotation as A
import qualified Reporting.Error.Syntax as E



-- SPACE PARSING


type Parser x a =
  P.Parser x (a, A.Position)



-- CHOMP


chomp :: (E.Space -> Cursor -> x) -> P.Parser x ()
chomp toError =
  P.Parser $ \_ (P.State pos end indent cur modes) ->
    let
      !(# status, newPos, newCur #) = eatSpaces pos end cur
    in
    case status of
      Good ->
        let
          !newState = P.State newPos end indent newCur modes
        in
        P.cok () newState

      HasTab              -> P.cerr newCur (toError E.HasTab)
      HasNonUtf8          -> P.cerr newCur (toError E.HasNonUtf8)
      EndlessMultiComment -> P.cerr newCur (toError E.EndlessMultiComment)



-- CHECKS -- to be called right after a `chomp`


checkIndent :: A.Position -> (Cursor -> x) -> P.Parser x ()
checkIndent (A.Position endCur) toError =
  P.Parser $ \_ state@(P.State _ _ indent cur _) ->
    if P.isIndented indent cur
    then P.eok () state
    else P.eerr endCur toError


checkAligned :: (Indent -> Cursor -> x) -> P.Parser x ()
checkAligned toError =
  P.Parser $ \_ state@(P.State _ _ indent cur _) ->
    if P.isAligned indent cur
    then P.eok () state
    else P.eerr cur (toError indent)


checkFreshLine :: (Cursor -> x) -> P.Parser x ()
checkFreshLine toError =
  P.Parser $ \_ state@(P.State _ _ _ cur _) ->
    if P.isLineStart cur
    then P.eok () state
    else P.eerr cur toError



-- CHOMP AND CHECK


chompAndCheckIndent :: (E.Space -> Cursor -> x) -> (Cursor -> x) -> P.Parser x ()
chompAndCheckIndent toSpaceError toIndentError =
  P.Parser $ \_ (P.State pos end indent cur modes) ->
    let
      !(# status, newPos, newCur #) = eatSpaces pos end cur
    in
    case status of
      Good ->
        if P.isIndented indent newCur
        then
          let
            !newState = P.State newPos end indent newCur modes
          in
          P.cok () newState

        else
          P.cerr cur toIndentError

      HasTab              -> P.cerr newCur (toSpaceError E.HasTab)
      HasNonUtf8          -> P.cerr newCur (toSpaceError E.HasNonUtf8)
      EndlessMultiComment -> P.cerr newCur (toSpaceError E.EndlessMultiComment)



-- EAT SPACES


type Status :: UnliftedType
data Status
  = Good
  | HasTab
  | HasNonUtf8
  | EndlessMultiComment


eatSpaces :: P.Pos -> P.Pos -> Cursor -> (# Status, P.Pos, Cursor #)
eatSpaces pos end cur =
  if notLtAddr pos end then
    (# Good, pos, cur #)

  else
    case P.byteAt pos 0 of
      0x20 {-   -}  -> eatSpaces (P.plus pos 1) end (slide cur 1)
      0x0A {- \n -} -> eatSpaces (P.plus pos 1) end (newline cur)
      0x7B {- { -}  -> eatMultiComment pos end cur
      0x2D {- - -}  ->
        let !pos1 = P.plus pos 1 in
        if ltAddr pos1 end && eqIndex pos1 0 0x2D {- - -}
        then eatLineComment (P.plus pos 2) end (slide cur 2)
        else (# Good, pos, cur #)

      0x0D {- \r -} -> eatSpaces (P.plus pos 1) end cur
      0x09 {- \t -} -> (# HasTab, pos, cur #)
      _                   -> (# Good, pos, cur #)



-- LINE COMMENTS


eatLineComment :: P.Pos -> P.Pos -> Cursor -> (# Status, P.Pos, Cursor #)
eatLineComment pos end cur =
  if notLtAddr pos end then
    (# Good, pos, cur #)

  else
    case P.byteAt pos 0 of
      0x0A {-\n-} ->
        eatSpaces (P.plus pos 1) end (newline cur)

      word ->
        let !newPos = P.skipUtf8 pos end word in
        if ltAddr pos newPos
        then eatLineComment newPos end (slide cur 1)
        else (# HasNonUtf8, pos, cur #)



-- MULTI COMMENTS


eatMultiComment :: P.Pos -> P.Pos -> Cursor -> (# Status, P.Pos, Cursor #)
eatMultiComment pos end cur =
  let
    !pos2 = P.plus pos 2
  in
  if notLtAddr pos2 end then
    (# Good, pos, cur #)

  else if eqIndex pos 1 0x2D {- - -} then

    if eqIndex pos2 0 0x7C {- | -} then
      (# Good, pos, cur #)
    else
      let
        !(# status, newPos, newCur #) =  eatMultiCommentHelp pos2 end (slide cur 2) 1
      in
      case status of
        MultiGood    -> eatSpaces newPos end newCur
        MultiTab     -> (# HasTab, newPos, newCur #)
        MultiNonUtf8 -> (# HasNonUtf8, newPos, newCur #)
        MultiEndless -> (# EndlessMultiComment, pos, cur #)

  else
    (# Good, pos, cur #)


type MultiStatus :: UnliftedType
data MultiStatus
  = MultiGood
  | MultiTab
  | MultiNonUtf8
  | MultiEndless


eatMultiCommentHelp :: P.Pos -> P.Pos -> Cursor -> Word -> (# MultiStatus, P.Pos, Cursor #)
eatMultiCommentHelp pos end cur openComments =
  if notLtAddr pos end
  then (# MultiEndless, pos, cur #)
  else
    case P.byteAt pos 0 of
      0x0A {-\n-} ->
        eatMultiCommentHelp (P.plus pos 1) end (newline cur) openComments

      0x09 {-\t-} ->
        (# MultiTab, pos, cur #)

      0x2D {---} | isPos1 0x7D {- } -} ->
        if openComments == 1
        then (# MultiGood, P.plus pos 2, slide cur 2 #)
        else eatMultiCommentHelp (P.plus pos 2) end (slide cur 2) (openComments - 1)

      0x7B {- { -} | isPos1 0x2D {---} ->
        eatMultiCommentHelp (P.plus pos 2) end (slide cur 2) (openComments + 1)

      word ->
        let !newPos = P.skipUtf8 pos end word in
        if ltAddr pos newPos
        then eatMultiCommentHelp newPos end (slide cur 1) openComments
        else (# MultiNonUtf8, pos, cur #)
  where
    isPos1 w =
      let
        !pos1 = P.plus pos 1
      in
      ltAddr pos1 end && eqIndex pos1 0 w




-- DOCUMENTATION COMMENT


docComment :: (Cursor -> x) -> (E.Space -> Cursor -> x) -> P.Parser x Src.Comment
docComment toExpectation toSpaceError =
  P.Parser $ \fpc (P.State pos end indent cur modes) ->
    let
      !pos3 = P.plus pos 3
    in
    if leAddr pos3 end
      && eqIndex pos 0 0x7B {- { -}
      && eqIndex pos 1 0x2D {- - -}
      && eqIndex pos 2 0x7C {- | -}
    then
      let
        !cur3 = slide cur 3
        !(# status, newPos, newCur #) =  eatMultiCommentHelp pos3 end cur3 1
      in
      case status of
        MultiGood ->
          let
            !snippet = P.Snippet fpc pos3 (P.plus newPos (-2)) cur3
            !comment = Src.Comment snippet
            !newState = P.State newPos end indent newCur modes
          in
          P.cok comment newState

        MultiTab     -> P.cerr newCur (toSpaceError E.HasTab)
        MultiNonUtf8 -> P.cerr newCur (toSpaceError E.HasNonUtf8)
        MultiEndless -> P.cerr cur    (toSpaceError E.EndlessMultiComment)
    else
      P.eerr cur toExpectation

