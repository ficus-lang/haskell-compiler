{-# LANGUAGE BangPatterns, PatternSynonyms, QuasiQuotes #-}
module AST.Prim.TypeVar
  ( Var(..)
  , Constraint(Any, Comparable, Appendable, CompAppend, Number)
  , varFromAddr
  , varFromString
  , varToChars
  , varToString
  --
  , unifyFlexWithFlex
  , unifyRigidWithFlex
  --
  , a, b, c
  --
  , genAny
  , genComparable
  , genAppendable
  , genCompAppend
  , genNumber
  --
  , genIndexed
  --
  , eVar
  , dVar
  )
  where


import Data.Bits (unsafeShiftL, (.|.))
import GHC.Word (Word8)

import Bytes.Cursor (Pos)
import qualified Bytes.Decode as D
import qualified Bytes.Encode as E
import qualified Literals
import qualified String as S



-- TYPE VARIABLE
--
-- Type variables have constraints that only unify with a limited set of types.
-- They are useful for some common infix operators:
--
--   (<)  : comparable -> comparable -> Bool
--   (+)  : number -> number -> number
--   (*)  : number -> number -> number
--


data Var = Var S.String {-# UNPACK #-} !Constraint


instance Eq Var where
  (==) (Var x (Constraint x')) (Var y (Constraint y')) =
    x' == y' && x == y

instance Ord Var where
  compare (Var x (Constraint x')) (Var y (Constraint y'))
    | x' == y'  = compare x y
    | x' <  y'  = LT
    | otherwise = GT



-- TYPE VARIABLE CONSTRAINT
--
-- Connstraints are represented as numbers so that they can be unified quickly
-- using a lookup table.


newtype Constraint = Constraint Word8

{-# INLINE Any        #-}
{-# INLINE Comparable #-}
{-# INLINE Appendable #-}
{-# INLINE CompAppend #-}
{-# INLINE Number     #-}

{-# COMPLETE Any, Comparable, Appendable, CompAppend, Number :: Constraint #-}
pattern Any, Comparable, Appendable, CompAppend, Number :: Constraint

pattern Any        = Constraint 0
pattern Comparable = Constraint 1
pattern Appendable = Constraint 2
pattern CompAppend = Constraint 3
pattern Number     = Constraint 4




-- UNIFY FLEX WITH FLEX


{-# INLINE unifyFlexWithFlex #-}
unifyFlexWithFlex :: Constraint -> Constraint -> a -> a -> a -> a -> a -> a
unifyFlexWithFlex (Constraint x) (Constraint y) unifyEqual unifyLeft unifyRight unifyCompAppend unifyError =
  case Literals.at flexWithFlex (unsafeShiftL x 4 .|. y) of
    0 -> unifyEqual
    1 -> unifyLeft
    2 -> unifyRight
    3 -> unifyCompAppend
    _       -> unifyError


flexWithFlex :: Literals.Table
flexWithFlex =
  [Literals.table|
    0 2 2 2 2 _ _ _ _ _ _ _ _ _ _ _
    1 0 3 2 2 _ _ _ _ _ _ _ _ _ _ _
    1 3 0 2 _ _ _ _ _ _ _ _ _ _ _ _
    1 1 1 0 _ _ _ _ _ _ _ _ _ _ _ _
    1 1 _ _ 0 _ _ _ _ _ _ _ _ _ _ _
    _ _ _ _ _ _ _ _ _ _ _ _ _ _ _ _
    _ _ _ _ _ _ _ _ _ _ _ _ _ _ _ _
    _ _ _ _ _ _ _ _ _ _ _ _ _ _ _ _
    _ _ _ _ _ _ _ _ _ _ _ _ _ _ _ _
    _ _ _ _ _ _ _ _ _ _ _ _ _ _ _ _
    _ _ _ _ _ _ _ _ _ _ _ _ _ _ _ _
    _ _ _ _ _ _ _ _ _ _ _ _ _ _ _ _
    _ _ _ _ _ _ _ _ _ _ _ _ _ _ _ _
    _ _ _ _ _ _ _ _ _ _ _ _ _ _ _ _
    _ _ _ _ _ _ _ _ _ _ _ _ _ _ _ _
    _ _ _ _ _ _ _ _ _ _ _ _ _ _ _ _
  |]



-- UNIFY RIGID WITH FLEX


{-# INLINE unifyRigidWithFlex #-}
unifyRigidWithFlex :: Constraint -> Constraint -> a -> a -> a
unifyRigidWithFlex (Constraint x) (Constraint y) ok err =
  case Literals.at rigidWithFlex (unsafeShiftL x 4 .|. y) of
    0 -> ok
    _       -> err


rigidWithFlex :: Literals.Table
rigidWithFlex =
  [Literals.table|
    0 _ _ _ _ _ _ _ _ _ _ _ _ _ _ _
    0 0 _ _ _ _ _ _ _ _ _ _ _ _ _ _
    0 _ 0 _ _ _ _ _ _ _ _ _ _ _ _ _
    0 0 0 0 _ _ _ _ _ _ _ _ _ _ _ _
    0 0 _ _ 0 _ _ _ _ _ _ _ _ _ _ _
    _ _ _ _ _ _ _ _ _ _ _ _ _ _ _ _
    _ _ _ _ _ _ _ _ _ _ _ _ _ _ _ _
    _ _ _ _ _ _ _ _ _ _ _ _ _ _ _ _
    _ _ _ _ _ _ _ _ _ _ _ _ _ _ _ _
    _ _ _ _ _ _ _ _ _ _ _ _ _ _ _ _
    _ _ _ _ _ _ _ _ _ _ _ _ _ _ _ _
    _ _ _ _ _ _ _ _ _ _ _ _ _ _ _ _
    _ _ _ _ _ _ _ _ _ _ _ _ _ _ _ _
    _ _ _ _ _ _ _ _ _ _ _ _ _ _ _ _
    _ _ _ _ _ _ _ _ _ _ _ _ _ _ _ _
    _ _ _ _ _ _ _ _ _ _ _ _ _ _ _ _
  |]



-- TO CHARS


varToChars :: Var -> [Char]
varToChars (Var name _) =
  S.toChars name


varToString :: Var -> S.String
varToString (Var name _) =
  name



-- FROM SOURCE
--
-- When reading a variable from a source file, it may be either a Var or a Con
-- depending on the particular name. It will get turned into an Ext in a later
-- phase depending on the usage.


{-# INLINE varFromAddr #-}
varFromAddr :: Pos -> Pos -> IO Var
varFromAddr pos end =
  varFromString <$> S.fromAddr pos end


varFromString :: S.String -> Var
varFromString s
  | S.size s < 6                = Var s Any
  | S.startsWith comparable s   = Var s Comparable
  | S.startsWith appendable s   = Var s Appendable
  | S.startsWith compappend s   = Var s CompAppend
  | S.startsWith number     s   = Var s Number
  | otherwise                   = Var s Any



-- CONSTRAINT PREFIXES


comparable :: S.String; comparable = [S.ascii|comparable|]
appendable :: S.String; appendable = [S.ascii|appendable|]
compappend :: S.String; compappend = [S.ascii|compappend|]
number     :: S.String; number     = [S.ascii|number|]



-- VARIABLES


a :: Var; a = Var [S.ascii|a|] Any
b :: Var; b = Var [S.ascii|b|] Any
c :: Var; c = Var [S.ascii|c|] Any



-- GENERATE VARIABLES


genAny :: Int -> Var
genAny index =
  Var (S.letterName index) Any



-- GENERATE CONSTRAINTS


genComparable :: Int -> Var; genComparable i = Var (genIndexed comparable i) Comparable
genAppendable :: Int -> Var; genAppendable i = Var (genIndexed appendable i) Appendable
genCompAppend :: Int -> Var; genCompAppend i = Var (genIndexed compappend i) CompAppend
genNumber     :: Int -> Var; genNumber     i = Var (genIndexed number     i) Number



-- GEN INDEXED NAME


genIndexed :: S.String -> Int -> S.String
genIndexed =
  S.indexed



-- BINARY FORMAT


eVar :: Var -> E.Builder
eVar (Var name (Constraint con)) =
  E.string8 name <> E.u8 con


dVar :: D.Decoder Var
dVar =
  do  name <- D.string8
      fmap (\n -> Var name (Constraint n)) D.u8
