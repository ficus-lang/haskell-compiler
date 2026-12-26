{-# LANGUAGE BangPatterns, OverloadedStrings, QuasiQuotes, UnboxedTuples, UnliftedDatatypes #-}
module Parse.Variable
  ( lower
  , upper
  , moduleName
  , Upper(..)
  , foreignUpper
  , foreignAlpha
  --
  , isKeyword
  , keywordSet
  --
  , isDot
  , chompUpperVar
  , chompLowerVar
  , chompInners
  )
  where


import qualified Data.Set as Set
import GHC.Base (UnliftedType)

import Bytes.Keywords (isKeyword)
import qualified AST.Source as Src
import qualified AST.Prim.Module as Module
import qualified AST.Prim.Name as N
import qualified Bytes.Chomp as Var
import Parse.Primitives (Parser, Cursor, eqIndex, eqAddr, ltAddr, slide)
import qualified Parse.Primitives as P
import qualified Parse.ElmStrict as ElmStrict



-- LOCAL UPPER


upper :: (P.Pos -> P.Pos -> IO name) -> (Cursor -> x) -> Parser x name
upper fromAddr toError =
  P.Parser $ \_ (P.State pos end indent cur modes) ->
    let !(# newPos, newCur #) = chompUpperVar pos end cur in
    if eqAddr pos newPos then
      P.eerr cur toError
    else
      do  let !newState = P.State newPos end indent newCur modes
          !name <- fromAddr pos newPos
          P.cok name newState



-- LOCAL LOWER


lower :: (P.Pos -> P.Pos -> IO name) -> (Cursor -> x) -> Parser x name
lower fromAddr toError =
  P.Parser $ \_ (P.State pos end indent cur modes) ->
    let !(# newPos, newCur #) = chompLowerVar pos end cur in
    if eqAddr pos newPos then
      P.eerr cur toError
    else
      if isKeyword pos newPos
      then P.eerr cur toError
      else
        if refusedUnderscore modes pos end then P.eerr cur toError else      -- (fix/elm-strict)
              do  let !newState = P.State newPos end indent newCur modes
                  !name <- fromAddr pos newPos
                  P.cok name newState



-- MODULE NAME


moduleName :: (Cursor -> x) -> Parser x Module.Name
moduleName toError =
  P.Parser $ \_ (P.State pos end indent cur modes) ->
    let
      !(# pos1, cur1 #) = chompUpperVar pos end cur
    in
    if eqAddr pos pos1 then
      P.eerr cur toError
    else
      let
        !(# status, newPos, newCur #) = moduleNameHelp pos1 end cur1
      in
      case status of
        Good ->
          do  let !newState = P.State newPos end indent newCur modes
              !name <- Module.fromAddr pos newPos
              P.cok name newState

        Bad ->
          P.cerr newCur toError


type ModuleNameStatus :: UnliftedType
data ModuleNameStatus
  = Good
  | Bad


moduleNameHelp :: P.Pos -> P.Pos -> Cursor -> (# ModuleNameStatus, P.Pos, Cursor #)
moduleNameHelp pos end cur =
  if isDot pos end then
    let
      !pos1 = P.plus pos 1
      !(# newPos, newCur #) = chompUpperVar pos1 end (slide cur 1)
    in
    if eqAddr pos1 newPos then
      (# Bad, newPos, newCur #)
    else
      moduleNameHelp newPos end newCur

  else
    (# Good, pos, cur #)



-- FOREIGN UPPER


data Upper name
  = Unqualified name
  | Qualified Module.Prefix name


foreignUpper :: (P.Pos -> P.Pos -> IO name) -> (Cursor -> x) -> Parser x (Upper name)
foreignUpper fromAddr toError =
  P.Parser $ \_ (P.State pos end indent cur modes) ->
    let !(# upperStart, upperEnd, newCur #) = foreignUpperHelp pos end cur in
    if eqAddr upperStart upperEnd
    then P.eerr newCur toError
    else
      do  let !newState = P.State upperEnd end indent newCur modes
          !upperName <-
            if eqAddr upperStart pos
            then Unqualified <$> fromAddr upperStart upperEnd
            else
              do  !home <- Module.prefixFromAddr pos (P.plus upperStart (-1))
                  !name <- fromAddr upperStart upperEnd
                  return (Qualified home name)
          P.cok upperName newState


foreignUpperHelp :: P.Pos -> P.Pos -> Cursor -> (# P.Pos, P.Pos, Cursor #)
foreignUpperHelp pos end cur
  | eqAddr pos newPos = (# pos, pos, cur #)
  | isDot newPos end  = foreignUpperHelp (P.plus newPos 1) end (slide newCur 1)
  | otherwise         = (# pos, newPos, newCur #)
  where
    !(# newPos, newCur #) =  chompUpperVar pos end cur



-- FOREIGN ALPHA


foreignAlpha :: (Cursor -> x) -> Parser x Src.Expr_
foreignAlpha toError =
  P.Parser $ \_ (P.State pos end indent cur modes) ->
    let
      !refused = refusedUnderscore modes pos end      -- (fix/elm-strict)
      !(# lowerPos, lowerCur #) = if refused then (# pos, cur #) else chompLowerVar pos end cur
    in
    if ltAddr pos lowerPos
     then
      if isKeyword pos lowerPos
      then P.eerr cur toError
      else
        do  !name <- N.fromAddr pos lowerPos
            P.cok (Src.Var Src.LowVar name) (P.State lowerPos end indent lowerCur modes)
     else
      let
        !(# upperPos, upperCur #) = chompUpperVar pos end cur
      in
      if eqAddr pos upperPos
      then P.eerr cur toError
      else loop pos pos upperPos end indent upperCur modes
  where
    loop moduleStart prevStart prevEnd end indent cur modes =
      if isDot prevEnd end
      then
        let
          !pos = P.plus prevEnd 1
          !refused = refusedUnderscore modes pos end      -- (fix/elm-strict)
          !(# lowerPos, lowerCur #) = if refused then (# pos, slide cur 1 #) else chompLowerVar pos end (slide cur 1)
        in
        if ltAddr pos lowerPos
         then
          do  !home <- Module.prefixFromAddr moduleStart prevEnd
              !name <- N.fromAddr pos lowerPos
              P.cok (Src.VarQual Src.LowVar home name) (P.State lowerPos end indent lowerCur modes)
         else
          let
            !(# upperPos, upperCur #) = chompUpperVar pos end (slide cur 1)
          in
          if ltAddr pos upperPos
          then loop moduleStart pos upperPos end indent upperCur modes
          else done moduleStart prevStart prevEnd end indent cur modes
      else
        done moduleStart prevStart prevEnd end indent cur modes

    done moduleStart upperStart upperEnd end indent cur modes =
      if eqAddr moduleStart upperStart
      then
        do  !name <- N.fromAddr upperStart upperEnd
            P.cok (Src.Var Src.CapVar name) (P.State upperEnd end indent cur modes)
      else
        do  !home <- Module.prefixFromAddr moduleStart (P.plus upperStart (-1))
            !name <- N.fromAddr upperStart upperEnd
            P.cok (Src.VarQual Src.CapVar home name) (P.State upperEnd end indent cur modes)



--------------------------------------------------------------------------------
-- HELPERS ---------------------------------------------------------------------
--------------------------------------------------------------------------------



-- DOTS


{-# INLINE isDot #-}
isDot :: P.Pos -> P.Pos -> Bool
isDot pos end =
  ltAddr pos end && eqIndex pos 0 0x2e {-.-}



-- UPPER VAR


chompUpperVar :: P.Pos -> P.Pos -> Cursor -> (# P.Pos, Cursor #)
chompUpperVar pos end cur =
  if ltAddr pos end
  then
    let
      !next = Var.chompUpper pos end (P.byteAt pos 0)
    in
    if eqAddr pos next
    then (# pos, cur #)
    else chompInners next end (slide cur 1)
  else
    (# pos, cur #)



-- LOWER VAR


chompLowerVar :: P.Pos -> P.Pos -> Cursor -> (# P.Pos, Cursor #)
chompLowerVar pos end cur =
  if ltAddr pos end
  then
    let
      !next = Var.chompLower pos end (P.byteAt pos 0)
    in
    if ltAddr pos next
    then chompInners next end (slide cur 1)
    else if underscoreName pos end
    then chompInners (P.plus pos 1) end (slide cur 1)
    else (# pos, cur #)
  else
    (# pos, cur #)


-- Firmiana (fix/elm-strict): in the Elm mode a name does not start with an underscore (Elm reads no name there)
refusedUnderscore :: P.Modes -> P.Pos -> P.Pos -> Bool
refusedUnderscore modes pos end =
  ltAddr pos end && eqIndex pos 0 0x5F {-_-} && ElmStrict.isStrict modes


-- Firmiana (track E4): a name may start with an underscore when a letter, digit or underscore follows,
-- `_b_`; a lone `_` stays the wildcard
underscoreName :: P.Pos -> P.Pos -> Bool
underscoreName pos end =
  let !pos1 = P.plus pos 1 in
  ltAddr pos1 end
  && eqIndex pos 0 0x5F {-_-}
  && ltAddr pos1 (Var.chompInner pos1 end (P.byteAt pos1 0))



-- INNERS


chompInners :: P.Pos -> P.Pos -> Cursor -> (# P.Pos, Cursor #)
chompInners pos end !cur =
  if ltAddr pos end
  then
    let
      !next = Var.chompInner pos end (P.byteAt pos 0)
    in
    if ltAddr pos next
    then chompInners next end (slide cur 1)
    else (# pos, cur #)
  else
    (# pos, cur #)




--------------------------------------------------------------------------------
-- KEYWORDS --------------------------------------------------------------------
--------------------------------------------------------------------------------



-- KEYWORDS
--
-- Bytes.Keywords.isKeyword has the same list.


keywordSet :: Set.Set [Char]
keywordSet =
  Set.fromList
    ["as","if","in","of"
    ,"let","case","else","port","then","type"
    ,"where","import","module","exposing"
    ]
