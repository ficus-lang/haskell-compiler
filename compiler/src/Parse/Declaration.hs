{-# OPTIONS_GHC -Wall -fno-warn-unused-do-bind #-}
{-# LANGUAGE BangPatterns, ExtendedLiterals, MagicHash, OverloadedStrings #-}
module Parse.Declaration
  ( Decl(..)
  , declaration
  , declarationWith
  , infix_
  )
  where


import GHC.Exts (isTrue#)
import GHC.Prim
import GHC.Word (Word8(..))

import qualified AST.Source as Src
import qualified AST.Prim.Name as N
import qualified AST.Prim.Operator as Op
import qualified AST.Prim.TypeName as T
import qualified AST.Prim.TypeVar as T
import qualified Parse.Constraints as Constraints
import qualified Parse.ElmStrict as ElmStrict
import qualified Parse.Expression as Expr
import qualified Parse.Pattern as Pattern
import qualified Parse.Keyword as Keyword
import qualified Parse.Members as Members
import qualified Parse.Space as Space
import qualified Parse.Symbol as Symbol
import qualified Parse.Type as Type
import qualified Parse.Variable as Var
import Parse.Primitives hiding (State)
import qualified Parse.Primitives as P
import qualified Reporting.Annotation as A
import qualified Reporting.Error.Syntax as E



-- DECLARATION


data Decl
  = Value (Maybe Src.Comment) (A.Located Src.Value)
  | Union (Maybe Src.Comment) (A.Located Src.Union)
  | UnionWith (Maybe Src.Comment) (A.Located Src.Union) [A.Located Src.Value]   -- Ficus (ATTACH A1): with a `where` block; the values have mangled names
  | Alias (Maybe Src.Comment) (A.Located Src.Alias)
  | Port (Maybe Src.Comment) Src.Port


declaration :: Space.Parser E.Decl Decl
declaration =
  declarationWith []


-- Ficus (FFI-a1): with extra declaration parsers tried first (`extern` in a .fic module, Parse.Extern)
declarationWith :: [Maybe Src.Comment -> A.Position -> Space.Parser E.Decl Decl] -> Space.Parser E.Decl Decl
declarationWith extras =
  do  maybeDocs <- chompDocComment
      start <- getPosition
      oneOf E.DeclStart $
        [ extra maybeDocs start | extra <- extras ] ++
        [ typeDecl maybeDocs start
        , portDecl maybeDocs
        , valueDecl maybeDocs start
        ]



-- DOC COMMENT


chompDocComment :: Parser E.Decl (Maybe Src.Comment)
chompDocComment =
  oneOfWithFallback
    [
      do  docComment <- Space.docComment E.DeclStart E.DeclSpace
          Space.chomp E.DeclSpace
          Space.checkFreshLine E.DeclFreshLineAfterDocComment
          return (Just docComment)
    ]
    Nothing



-- DEFINITION and ANNOTATION


{-# INLINE valueDecl #-}
valueDecl :: Maybe Src.Comment -> A.Position -> Space.Parser E.Decl Decl
valueDecl =
  valueDeclWith (Space.checkFreshLine E.DeclDefNameRepeat)


-- the check that the repeated name of an annotated definition starts its line is a parameter (a member in a
-- `where` block is aligned with its siblings, not at column 0)
valueDeclWith :: Parser E.DeclDef () -> Maybe Src.Comment -> A.Position -> Space.Parser E.Decl Decl
valueDeclWith checkLine maybeDocs start =
  do  name <- Var.lower N.fromAddr E.DeclStart
      end <- getPosition
      specialize (E.DeclDef name) $
        do  Space.chompAndCheckIndent E.DeclDefSpace E.DeclDefIndentEquals
            oneOf E.DeclDefEquals
              [
                do  word1 0x3A#Word8 {-:-} E.DeclDefEquals
                    Space.chompAndCheckIndent E.DeclDefSpace E.DeclDefIndentType
                    (tipe0, typeEnd) <- specialize E.DeclDefType Type.expression
                    -- Ficus (ATTACH A2): a `where` block of constraints makes hidden leading parameters
                    -- (fix/elm-strict) not in the Elm mode
                    elm <- ElmStrict.strict
                    (tipe, hidden) <- if elm then return (tipe0, []) else Constraints.signatureWhere typeEnd tipe0
                    checkLine
                    defName <- chompMatchingName name
                    Space.chompAndCheckIndent E.DeclDefSpace E.DeclDefIndentEquals
                    chompDefArgsAndBody maybeDocs start defName (Just tipe) (reverse hidden)
              ,
                chompDefArgsAndBody maybeDocs start (A.at start end name) Nothing []
              ]


-- like chompDocComment, but the next member is aligned with its siblings instead of at column 0
chompMemberDocComment :: Parser E.Decl (Maybe Src.Comment)
chompMemberDocComment =
  oneOfWithFallback
    [
      do  docComment <- Space.docComment E.DeclStart E.DeclSpace
          Space.chomp E.DeclSpace
          Space.checkAligned (\_ cur -> E.DeclFreshLineAfterDocComment cur)
          return (Just docComment)
    ]
    Nothing


-- Ficus (ATTACH A1): one member of a `where` block, an ordinary definition (its documentation comment is ignored)
memberDecl :: Space.Parser E.Decl (A.Located Src.Value)
memberDecl =
  do  maybeDocs <- chompMemberDocComment
      start <- getPosition
      (decl, end) <- valueDeclWith (Space.checkAligned (\_ cur -> E.DeclDefNameRepeat cur)) maybeDocs start
      case decl of
        Value _ value -> return (value, end)
        _ -> P.Parser $ \_ (P.State _ _ _ cur) -> P.eerr cur E.DeclStart


chompDefArgsAndBody :: Maybe Src.Comment -> A.Position -> A.Located N.Name -> Maybe Src.Type -> [Src.Pattern] -> Space.Parser E.DeclDef Decl
chompDefArgsAndBody maybeDocs start name tipe revArgs =
  oneOf E.DeclDefEquals
    [ do  arg <- specialize E.DeclDefArg Pattern.term
          Space.chompAndCheckIndent E.DeclDefSpace E.DeclDefIndentEquals
          chompDefArgsAndBody maybeDocs start name tipe (arg : revArgs)
    , do  word1 0x3D#Word8 {-=-} E.DeclDefEquals
          Space.chompAndCheckIndent E.DeclDefSpace E.DeclDefIndentBody
          (body, end) <- specialize E.DeclDefBody Expr.expression
          let value = Src.Value name (reverse revArgs) body tipe
          let avalue = A.at start end value
          return (Value maybeDocs avalue, end)
    ]


chompMatchingName :: N.Name -> Parser E.DeclDef (A.Located N.Name)
chompMatchingName expectedName =
  let
    (P.Parser k) = Var.lower N.fromAddr E.DeclDefNameRepeat
  in
  P.Parser $ \fpc state@(P.State _ _ _ start) ->
    let
      cokL name newState@(P.State _ _ _ end) =
        if expectedName == name
        then P.cok (A.At (A.Region start end) name) newState
        else P.cerr start (E.DeclDefNameMatch name)

      eokL name newState@(P.State _ _ _ end) =
        if expectedName == name
        then P.eok (A.At (A.Region start end) name) newState
        else P.eerr start (E.DeclDefNameMatch name)
    in
    do  result <- k fpc state
        case result of
          P.Cok name newState -> cokL name newState
          P.Eok name newState -> eokL name newState
          P.Cerr c t -> P.cerr c t
          P.Eerr c t -> P.eerr c t



-- TYPE DECLARATIONS


{-# INLINE typeDecl #-}
typeDecl :: Maybe Src.Comment -> A.Position -> Space.Parser E.Decl Decl
typeDecl maybeDocs start =
  inContext E.DeclType (Keyword.type_ E.DeclStart) $
    do  Space.chompAndCheckIndent E.DT_Space E.DT_IndentName
        oneOf E.DT_Name
          [
            inContext E.DT_Alias (Keyword.alias_ E.DT_Name) $
              do  Space.chompAndCheckIndent E.AliasSpace E.AliasIndentEquals
                  (name, args) <- chompAliasNameToEquals
                  (tipe, end) <- specialize E.AliasBody Type.expression
                  elm <- ElmStrict.strict                 -- Ficus (fix/elm-strict): Elm's path in the Elm mode
                  if elm then return () else Members.noWhere end
                  let alias = A.at start end (Src.Alias name args tipe)
                  return (Alias maybeDocs alias, end)
          ,
            specialize E.DT_Union $
              do  (name, args) <- chompCustomNameToEquals
                  (firstVariant, firstEnd) <- Type.variant
                  (variants, variantsEnd) <- chompVariants [firstVariant] firstEnd
                  elm <- ElmStrict.strict                 -- Ficus (fix/elm-strict): no `where` block in the Elm mode
                  (members, end) <- if elm then return ([], variantsEnd) else Members.whereBlock memberDecl variantsEnd
                  let union = A.at start variantsEnd (Src.Union name args variants)
                  case members of
                    [] -> return (Union maybeDocs union, end)
                    _  ->
                      let A.At _ tname = name in
                      return (UnionWith maybeDocs union (map (Members.mangleMember tname) members), end)
          ]



-- TYPE ALIASES


chompAliasNameToEquals :: Parser E.TypeAlias (A.Located T.Name, [A.Located T.Var])
chompAliasNameToEquals =
  do  name <- addLocation (Var.upper T.nameFromAddr E.AliasName)
      Space.chompAndCheckIndent E.AliasSpace E.AliasIndentEquals
      chompAliasNameToEqualsHelp name []


chompAliasNameToEqualsHelp :: A.Located T.Name -> [A.Located T.Var] -> Parser E.TypeAlias (A.Located T.Name, [A.Located T.Var])
chompAliasNameToEqualsHelp name args =
  oneOf E.AliasEquals
    [ do  arg <- addLocation (Var.lower T.varFromAddr E.AliasEquals)
          Space.chompAndCheckIndent E.AliasSpace E.AliasIndentEquals
          chompAliasNameToEqualsHelp name (arg:args)
    , do  word1 0x3D#Word8 {-=-} E.AliasEquals
          Space.chompAndCheckIndent E.AliasSpace E.AliasIndentBody
          return ( name, reverse args )
    ]



-- CUSTOM TYPES


chompCustomNameToEquals :: Parser E.CustomType (A.Located T.Name, [A.Located T.Var])
chompCustomNameToEquals =
  do  name <- addLocation (Var.upper T.nameFromAddr E.CT_Name)
      Space.chompAndCheckIndent E.CT_Space E.CT_IndentEquals
      chompCustomNameToEqualsHelp name []


chompCustomNameToEqualsHelp :: A.Located T.Name -> [A.Located T.Var] -> Parser E.CustomType (A.Located T.Name, [A.Located T.Var])
chompCustomNameToEqualsHelp name args =
  oneOf E.CT_Equals
    [ do  arg <- addLocation (Var.lower T.varFromAddr E.CT_Equals)
          Space.chompAndCheckIndent E.CT_Space E.CT_IndentEquals
          chompCustomNameToEqualsHelp name (arg:args)
    , do  word1 0x3D#Word8 {-=-} E.CT_Equals
          Space.chompAndCheckIndent E.CT_Space E.CT_IndentAfterEquals
          return ( name, reverse args )
    ]


chompVariants :: [(A.Located N.Name, [Src.Type])] -> A.Position -> Space.Parser E.CustomType [(A.Located N.Name, [Src.Type])]
chompVariants variants end =
  oneOfWithFallback
    [ do  Space.checkIndent end E.CT_IndentBar
          word1 0x7C#Word8 {-|-} E.CT_Bar
          Space.chompAndCheckIndent E.CT_Space E.CT_IndentAfterBar
          (variant, newEnd) <- Type.variant
          chompVariants (variant:variants) newEnd
    ]
    (reverse variants, end)



-- PORT


{-# INLINE portDecl #-}
portDecl :: Maybe Src.Comment -> Space.Parser E.Decl Decl
portDecl maybeDocs =
  inContext E.Port (Keyword.port_ E.DeclStart) $
    do  Space.chompAndCheckIndent E.PortSpace E.PortIndentName
        name <- addLocation (Var.lower N.fromAddr E.PortName)
        Space.chompAndCheckIndent E.PortSpace E.PortIndentColon
        word1 0x3A#Word8 {-:-} E.PortColon
        Space.chompAndCheckIndent E.PortSpace E.PortIndentType
        (tipe, end) <- specialize E.PortType Type.expression
        return
          ( Port maybeDocs (Src.Port name tipe)
          , end
          )



-- INFIX


-- INVARIANT: always chomps to a freshline
--
infix_ :: Parser E.Module (A.Located Src.Infix)
infix_ =
  let
    err = E.Infix
    _err = \_ -> E.Infix
  in
  do  start <- getPosition
      Keyword.infix_ err
      Space.chompAndCheckIndent _err err
      assoc <-
        oneOf err
          [ Keyword.left_  err >> return Op.Left
          , Keyword.right_ err >> return Op.Right
          , Keyword.non_   err >> return Op.Non
          ]
      Space.chompAndCheckIndent _err err
      prec <- precedence err
      Space.chompAndCheckIndent _err err
      word1 0x28#Word8 {-(-} err
      op <- Symbol.operator err _err
      word1 0x29#Word8 {-)-} err
      Space.chompAndCheckIndent _err err
      word1 0x3D#Word8 {-=-} err
      Space.chompAndCheckIndent _err err
      name <- Var.lower N.fromAddr err
      end <- getPosition
      Space.chomp _err
      Space.checkFreshLine err
      return (A.at start end (Src.Infix op assoc prec name))


precedence :: (Cursor -> x) -> Parser x Op.Precedence
precedence toExpectation =
  P.Parser $ \_ (P.State pos end indent cur) ->
    if P.notLtAddr pos end then
      P.eerr cur toExpectation

    else
      let !word = indexWord8OffAddr# pos 0# in
      if isDecDigit word then
        P.cok
          (Op.Precedence (fromIntegral (W8# word - 0x30 {-0-})))
          (P.State (plusAddr# pos 1#) end indent (P.slide cur 1#Word64))

      else
        P.eerr cur toExpectation


{-# INLINE isDecDigit #-}
isDecDigit :: Word8# -> Bool
isDecDigit word =
  isTrue# (leWord8# 0x30#Word8 word) && isTrue# (leWord8# word 0x39#Word8)
