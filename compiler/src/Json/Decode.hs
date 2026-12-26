{-# OPTIONS_GHC -Wall -fno-warn-unused-do-bind -fno-warn-name-shadowing #-}
{-# LANGUAGE BangPatterns, OverloadedStrings, QuasiQuotes, TemplateHaskell, UnboxedTuples #-}
module Json.Decode
  ( fromByteString
  , Decoder
  , jsonString
  , customString
  , bool
  , int
  , list
  , nonEmptyList
  , pair
  --
  , KeyDecoder(..)
  , dict
  , pairs
  , field
  , maybeField
  , keys
  --
  , oneOf
  , failure
  , mapError
  --
  , Error(..)
  , Problem(..)
  , DecodeExpectation(..)
  , ParseError(..)
  , StringProblem(..)
  )
  where


import qualified Data.ByteString.Internal as BS
import qualified Data.Map as Map
import qualified Data.NonEmptyList as NE
import GHC.Word (Word8)

import qualified Crash

import qualified Json.String as Json
import qualified Parse.Keyword_TH as TH
import qualified Parse.Primitives as P
import Parse.Primitives (Cursor, slide, newline)
import qualified Reporting.Annotation as A



-- RUNNERS


fromByteString :: Decoder x a -> BS.ByteString -> IO (Either (Error x) a)
fromByteString (Decoder decode) src =
  do  result <- P.fromByteString pFile BadEnd src
      case result of
        Right ast ->
          do  decoded <- decode ast
              case decoded of
                Right a   -> pure (Right a)
                Left prob -> pure (Left (DecodeProblem src prob))

        Left problem ->
          pure $ Left $ ParseProblem src problem



-- DECODERS


-- T5-A1r: first order (rank 1, so it can be translated to Firmiana).


newtype Decoder x a =
  Decoder (AST -> IO (Either (Problem x) a))



-- ERRORS


data Error x
  = DecodeProblem BS.ByteString (Problem x)
  | ParseProblem BS.ByteString ParseError



-- DECODE PROBLEMS


data Problem x
  = Field BS.ByteString (Problem x)
  | Index Int (Problem x)
  | OneOf (Problem x) [Problem x]
  | Failure A.Region x
  | Expecting A.Region DecodeExpectation


data DecodeExpectation
  = TObject
  | TArray
  | TString
  | TBool
  | TInt
  | TObjectWith BS.ByteString
  | TArrayPair Int



-- INSTANCES


instance Functor (Decoder x) where
  {-# INLINE fmap #-}
  fmap func (Decoder kA) =
    Decoder $ \ast ->
      do  result <- kA ast
          case result of
            Right a   -> return (Right (func a))
            Left prob -> return (Left prob)


instance Applicative (Decoder x) where
  {-# INLINE pure #-}
  pure a =
    Decoder $ \_ ->
      return (Right a)

  {-# INLINE (<*>) #-}
  (<*>) (Decoder kFunc) (Decoder kArg) =
    Decoder $ \ast ->
      do  resultFunc <- kFunc ast
          case resultFunc of
            Left prob -> return (Left prob)
            Right func ->
              do  resultArg <- kArg ast
                  case resultArg of
                    Left prob -> return (Left prob)
                    Right arg -> return (Right (func arg))


instance Monad (Decoder x) where
  {-# INLINE (>>=) #-}
  (>>=) (Decoder kA) callback =
    Decoder $ \ast ->
      do  result <- kA ast
          case result of
            Left prob -> return (Left prob)
            Right a ->
              case callback a of
                Decoder kB -> kB ast



-- STRINGS


jsonString :: Decoder x Json.String
jsonString =
  Decoder $ \(A.At region ast) ->
    case ast of
      String snippet ->
        Right <$> Json.fromSnippet snippet

      _ ->
        return (Left (Expecting region TString))


customString :: P.Parser x a -> (Cursor -> x) -> Decoder x a
customString parser toBadEnd =
  Decoder $ \(A.At region ast) ->
    case ast of
      String snippet ->
        do  result <- P.fromSnippet parser toBadEnd snippet
            case result of
              Right a -> return (Right a)
              Left  x -> return (Left (Failure region x))

      _ ->
        return (Left (Expecting region TString))



-- BOOL


bool :: Decoder x Bool
bool =
  Decoder $ \(A.At region ast) ->
    case ast of
      TRUE ->
        return (Right True)

      FALSE ->
        return (Right False)

      _ ->
        return (Left (Expecting region TBool))



-- INT


int :: Decoder x Int
int =
  Decoder $ \(A.At region ast) ->
    case ast of
      Int n ->
        return (Right n)

      _ ->
        return (Left (Expecting region TInt))



-- LISTS


list :: Decoder x a -> Decoder x [a]
list decoder =
  Decoder $ \(A.At region ast) ->
    case ast of
      Array asts ->
        listHelp decoder 0 asts []

      _ ->
        return (Left (Expecting region TArray))


listHelp :: Decoder x a -> Int -> [AST] -> [a] -> IO (Either (Problem x) [a])
listHelp decoder@(Decoder kA) !i asts revs =
  case asts of
    [] ->
      return (Right (reverse revs))

    ast:asts ->
      do  result <- kA ast
          case result of
            Right value -> listHelp decoder (i+1) asts (value:revs)
            Left prob   -> return (Left (Index i prob))



-- NON-EMPTY LISTS


nonEmptyList :: Decoder x a -> x -> Decoder x (NE.List a)
nonEmptyList decoder x =
  do  values <- list decoder
      case values of
        v:vs -> return (NE.List v vs)
        []   -> failure x



-- PAIR


pair :: Decoder x a -> Decoder x b -> Decoder x (a,b)
pair (Decoder kA) (Decoder decodeB) =
  Decoder $ \(A.At region ast) ->
    case ast of
      Array vs ->
        case vs of
          [astA,astB] ->
            do  resultA <- kA astA
                case resultA of
                  Left e -> return (Left (Index 0 e))
                  Right a ->
                    do  resultB <- decodeB astB
                        case resultB of
                          Left e  -> return (Left (Index 1 e))
                          Right b -> return (Right (a,b))

          _ ->
            return (Left (Expecting region (TArrayPair (length vs))))

      _ ->
        return (Left (Expecting region TArray))



-- OBJECTS


data KeyDecoder x a =
  KeyDecoder (P.Parser x a) (Cursor -> x)


dict :: (Ord k) => KeyDecoder x k -> Decoder x a -> Decoder x (Map.Map k a)
dict keyDecoder valueDecoder =
  Map.fromList <$> pairs keyDecoder valueDecoder


pairs :: KeyDecoder x k -> Decoder x a -> Decoder x [(k, a)]
pairs keyDecoder valueDecoder =
  Decoder $ \(A.At region ast) ->
    case ast of
      Object kvs ->
        pairsHelp keyDecoder valueDecoder kvs []

      _ ->
        return (Left (Expecting region TObject))


pairsHelp :: KeyDecoder x k -> Decoder x a -> [(P.Snippet, AST)] -> [(k, a)] -> IO (Either (Problem x) [(k, a)])
pairsHelp keyDecoder@(KeyDecoder keyParser toBadEnd) valueDecoder@(Decoder kA) kvs revs =
  case kvs of
    [] ->
      return (Right (reverse revs))

    (snippet, ast) : kvs ->
      do  result <- P.fromSnippet keyParser toBadEnd snippet
          case result of
            Left x ->
              return (Left (Failure (snippetToRegion snippet) x))

            Right key ->
              do  resultValue <- kA ast
                  case resultValue of
                    Right value ->
                      pairsHelp keyDecoder valueDecoder kvs ((key,value):revs)

                    Left prob ->
                      let !(P.Snippet fpc pos end _) = snippet in
                      return (Left (Field (P.sliceBytes fpc pos end) prob))


snippetToRegion :: P.Snippet -> A.Region
snippetToRegion (P.Snippet _ pos end cur) =
  A.Region cur (slide cur (fromIntegral (P.minus end pos)))



-- FIELDS


field :: BS.ByteString -> Decoder x a -> Decoder x a
field key (Decoder kA) =
  Decoder $ \(A.At region ast) ->
    case ast of
      Object kvs ->
        case findField key kvs of
          Just value ->
            do  result <- kA value
                case result of
                  Right a   -> return (Right a)
                  Left prob -> return (Left (Field key prob))

          Nothing ->
            return (Left (Expecting region (TObjectWith key)))

      _ ->
        return (Left (Expecting region TObject))


-- FFI-a2: an optional field (Nothing when the object lacks it; a present field must decode)
maybeField :: BS.ByteString -> Decoder x a -> Decoder x (Maybe a)
maybeField key (Decoder kA) =
  Decoder $ \(A.At region ast) ->
    case ast of
      Object kvs ->
        case findField key kvs of
          Just value ->
            do  result <- kA value
                case result of
                  Right a   -> return (Right (Just a))
                  Left prob -> return (Left (Field key prob))

          Nothing ->
            return (Right Nothing)

      _ ->
        return (Left (Expecting region TObject))


-- FFI-a2: the keys of an object, in source order
keys :: Decoder x [BS.ByteString]
keys =
  Decoder $ \(A.At region ast) ->
    case ast of
      Object kvs ->
        return (Right [ P.sliceBytes fpc pos end | (P.Snippet fpc pos end _, _) <- kvs ])

      _ ->
        return (Left (Expecting region TObject))


findField :: BS.ByteString -> [(P.Snippet, AST)] -> Maybe AST
findField key pairs =
  case pairs of
    [] ->
      Nothing

    (P.Snippet fpc pos end _, value) : remainingPairs ->
      if key == P.sliceBytes fpc pos end
      then Just value
      else findField key remainingPairs



-- ONE OF


oneOf :: [Decoder x a] -> Decoder x a
oneOf decoders =
  Decoder $ \ast ->
    case decoders of
      Decoder kA : decoders ->
        do  result <- kA ast
            case result of
              Right a -> return (Right a)
              Left e  -> oneOfHelp ast decoders e []

      [] ->
        $(Crash.crashIO 'oneOf) "Ran into (Json.Decode.oneOf [])"


oneOfHelp :: AST -> [Decoder x a] -> Problem x -> [Problem x] -> IO (Either (Problem x) a)
oneOfHelp ast decoders p ps =
  case decoders of
    Decoder kA : decoders ->
      do  result <- kA ast
          case result of
            Right a -> return (Right a)
            Left p' -> oneOfHelp ast decoders p' (p:ps)

    [] ->
      return (Left (oneOfError [] p ps))


oneOfError :: [Problem x] -> Problem x -> [Problem x] -> Problem x
oneOfError problems prob ps =
  case ps of
    [] ->
      OneOf prob problems

    p:ps ->
      oneOfError (prob:problems) p ps



-- FAILURE


failure :: x -> Decoder x a
failure x =
  Decoder $ \(A.At region _) ->
    return (Left (Failure region x))



-- ERRORS


mapError :: (x -> y) -> Decoder x a -> Decoder y a
mapError func (Decoder kA) =
  Decoder $ \ast ->
    do  result <- kA ast
        case result of
          Right a   -> return (Right a)
          Left prob -> return (Left (mapErrorHelp func prob))


mapErrorHelp :: (x -> y) -> Problem x -> Problem y
mapErrorHelp func problem =
  case problem of
    Field k p     -> Field k (mapErrorHelp func p)
    Index i p     -> Index i (mapErrorHelp func p)
    OneOf p ps    -> OneOf (mapErrorHelp func p) (map (mapErrorHelp func) ps)
    Failure r x   -> Failure r (func x)
    Expecting r e -> Expecting r e



-- AST


type AST =
  A.Located AST_


data AST_
  = Array [AST]
  | Object [(P.Snippet, AST)]
  | String P.Snippet
  | Int Int
  | TRUE
  | FALSE
  | NULL



-- PARSE


type Parser a =
  P.Parser ParseError a


data ParseError
  = Start Cursor
  | ObjectField Cursor
  | ObjectColon Cursor
  | ObjectEnd Cursor
  | ArrayEnd Cursor
  | StringProblem StringProblem Cursor
  | NoLeadingZeros Cursor
  | NoFloats Cursor
  | BadEnd Cursor

--  PIndex Int ParseError Cursor
--  PField Json.String ParseError Cursor


data StringProblem
  = BadStringEnd
  | BadStringControlChar
  | BadStringEscapeChar
  | BadStringEscapeHex
  | BadStringNotUtf8



-- PARSE AST


pFile :: Parser AST
pFile =
  do  spaces
      value <- pValue
      spaces
      return value


pValue :: Parser AST
pValue =
  P.addLocation $
  P.oneOf Start
    [ String <$> pString Start
    , pObject
    , pArray
    , pInt
    , pTrue  Start >> return TRUE
    , pFalse Start >> return FALSE
    , pNull  Start >> return NULL
    ]


pTrue  :: (Cursor -> x) -> P.Parser x ()
pFalse :: (Cursor -> x) -> P.Parser x ()
pNull  :: (Cursor -> x) -> P.Parser x ()

pTrue  = [TH.keyword|true|]
pFalse = [TH.keyword|false|]
pNull  = [TH.keyword|null|]



-- OBJECT


pObject :: Parser AST_
pObject =
  do  P.word1 0x7B {- { -} Start
      spaces
      P.oneOf ObjectField
        [ do  entry <- pField
              spaces
              pObjectHelp [entry]
        , do  P.word1 0x7D {-}-} ObjectEnd
              return (Object [])
        ]


pObjectHelp :: [(P.Snippet, AST)] -> Parser AST_
pObjectHelp revEntries =
  P.oneOf ObjectEnd
    [
      do  P.word1 0x2C {-,-} ObjectEnd
          spaces
          entry <- pField
          spaces
          pObjectHelp (entry:revEntries)
    ,
      do  P.word1 0x7D {-}-} ObjectEnd
          return (Object (reverse revEntries))
    ]


pField :: Parser (P.Snippet, AST)
pField =
  do  key <- pString ObjectField
      spaces
      P.word1 0x3A {-:-} ObjectColon
      spaces
      value <- pValue
      return (key, value)



-- ARRAY


pArray :: Parser AST_
pArray =
  do  P.word1 0x5B {-[-} Start
      spaces
      P.oneOf Start
        [ do  entry <- pValue
              spaces
              pArrayHelp 1 [entry]
        , do  P.word1 0x5D {-]-} ArrayEnd
              return (Array [])
        ]


pArrayHelp :: Int -> [AST] -> Parser AST_
pArrayHelp !len revEntries =
  P.oneOf ArrayEnd
    [
      do  P.word1 0x2C {-,-} ArrayEnd
          spaces
          entry <- pValue
          spaces
          pArrayHelp (len + 1) (entry:revEntries)
    ,
      do  P.word1 0x5D {-]-} ArrayEnd
          return (Array (reverse revEntries))
    ]



-- STRING


pString :: (Cursor -> ParseError) -> Parser P.Snippet
pString start =
  P.Parser $ \fpc (P.State pos end indent cur modes) ->
    if P.ltAddr pos end && P.eqIndex pos 0 0x22 {-"-} then

      let
        !pos1 = P.plus pos 1
        !cur1 = slide cur 1

        !(# status, newPos, newCur #) =
          pStringHelp pos1 end cur1
      in
      case status of
        GoodString ->
          let
            !snp = P.Snippet fpc pos1 (P.plus newPos (-1)) cur1
            !newState = P.State newPos end indent newCur modes
          in
          P.cok snp newState

        BadString problem ->
          P.cerr newCur (StringProblem problem)

    else
      P.eerr cur start


data StringStatus
  = GoodString
  | BadString StringProblem


pStringHelp :: P.Pos -> P.Pos -> Cursor -> (# StringStatus, P.Pos, Cursor #)
pStringHelp pos end cur =
  if P.notLtAddr pos end then
    (# BadString BadStringEnd, pos, cur #)

  else
    case P.byteAt pos 0 of
      0x22 {-"-} ->
        (# GoodString, P.plus pos 1, slide cur 1 #)

      0x0A {-\n-} ->
        (# BadString BadStringEnd, pos, cur #)

      0x5C {-\-} ->
        let !pos1 = P.plus pos 1 in
        if P.notLtAddr pos1 end then
          (# BadString BadStringEnd, pos1, slide cur 1 #)
        else
          case P.byteAt pos1 0 of
            0x22 {-"-} -> pStringHelp (P.plus pos 2) end (slide cur 2)
            0x5C {-\-} -> pStringHelp (P.plus pos 2) end (slide cur 2)
            0x2F {-/-} -> pStringHelp (P.plus pos 2) end (slide cur 2)
            0x62 {-b-} -> pStringHelp (P.plus pos 2) end (slide cur 2)
            0x66 {-f-} -> pStringHelp (P.plus pos 2) end (slide cur 2)
            0x6E {-n-} -> pStringHelp (P.plus pos 2) end (slide cur 2)
            0x72 {-r-} -> pStringHelp (P.plus pos 2) end (slide cur 2)
            0x74 {-t-} -> pStringHelp (P.plus pos 2) end (slide cur 2)
            0x75 {-u-} ->
              let !pos6 = P.plus pos 6 in
              if P.leAddr pos6 end
                && isHex (P.byteAt pos 2)
                && isHex (P.byteAt pos 3)
                && isHex (P.byteAt pos 4)
                && isHex (P.byteAt pos 5)
              then
                pStringHelp pos6 end (slide cur 6)
              else
                (# BadString BadStringEscapeHex, pos, cur #)

            _ ->
              (# BadString BadStringEscapeChar, pos, cur #)

      word ->
        if word < 0x20 then
          (# BadString BadStringControlChar, pos, cur #)
        else
          let !newPos = P.skipUtf8 pos end word in
          if P.eqAddr pos newPos
          then (# BadString BadStringNotUtf8, pos, cur #)
          else pStringHelp newPos end (slide cur 1)


isHex :: Word8 -> Bool
isHex w =
     0x30 {-0-} <= w && w <= 0x39 {-9-}
  || 0x61 {-a-} <= w && w <= 0x66 {-f-}
  || 0x41 {-A-} <= w && w <= 0x46 {-F-}



-- SPACES


spaces :: Parser ()
spaces =
  P.Parser $ \_ state@(P.State pos end indent cur modes) ->
    let
      !(# newPos, newCur #) =
        eatSpaces pos end cur
    in
    if P.eqAddr pos newPos then
      P.eok () state
    else
      let
        !newState =
          P.State newPos end indent newCur modes
      in
      P.cok () newState


eatSpaces :: P.Pos -> P.Pos -> Cursor -> (# P.Pos, Cursor #)
eatSpaces pos end cur =
  if P.notLtAddr pos end then
    (# pos, cur #)

  else
    case P.byteAt pos 0 of
      0x20 {-  -} -> eatSpaces (P.plus pos 1) end (slide cur 1)
      0x09 {-\t-} -> eatSpaces (P.plus pos 1) end (slide cur 1)
      0x0A {-\n-} -> eatSpaces (P.plus pos 1) end (newline cur)
      0x0D {-\r-} -> eatSpaces (P.plus pos 1) end cur
      _ ->
        (# pos, cur #)



-- INTS


pInt :: Parser AST_
pInt =
  P.Parser $ \_ (P.State pos end indent cur modes) ->
    if P.notLtAddr pos end then
      P.eerr cur Start

    else
      let !word = P.byteAt pos 0 in
      if not (isDecimalDigit word) then
        P.eerr cur Start

      else if word == 0x30 {-0-} then

        let
          !pos1 = P.plus pos 1
          !newState = P.State pos1 end indent (slide cur 1) modes
        in
        if P.ltAddr pos1 end then
          let !word1 = P.byteAt pos1 0 in
          if isDecimalDigit word1 then
            P.cerr (slide cur 1) NoLeadingZeros
          else if word1 == 0x2E {-.-} then
            P.cerr (slide cur 1) NoFloats
          else
            P.cok (Int 0) newState
        else
          P.cok (Int 0) newState

      else
        let
          !(# status, n, newPos #) =
            chompInt (P.plus pos 1) end (fromIntegral word - 0x30 {-0-})

          !len = fromIntegral (P.minus newPos pos)
        in
        case status of
          GoodInt ->
            let
              !newState =
                P.State newPos end indent (slide cur len) modes
            in
            P.cok (Int n) newState

          BadIntEnd ->
            P.cerr (slide cur len) NoFloats


data IntStatus = GoodInt | BadIntEnd


chompInt :: P.Pos -> P.Pos -> Int -> (# IntStatus, Int, P.Pos #)
chompInt pos end n =
  if P.ltAddr pos end then
    let !word = P.byteAt pos 0 in
    if isDecimalDigit word then
      let !m = 10 * n + fromIntegral (word - 0x30 {-0-}) in
      chompInt (P.plus pos 1) end m
    else if word == 0x2E {-.-} || word == 0x65 {-e-} || word == 0x45 {-E-} then
      (# BadIntEnd, n, pos #)
    else
      (# GoodInt, n, pos #)

  else
    (# GoodInt, n, pos #)


{-# INLINE isDecimalDigit #-}
isDecimalDigit :: Word8 -> Bool
isDecimalDigit w =
  w <= 0x39 {-9-} && w >= 0x30 {-0-}
