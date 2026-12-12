{-# LANGUAGE TemplateHaskell #-}
module Parse.Keyword_TH
  ( keyword
  )
  where


import Control.Monad (foldM)
import qualified Data.Char as Char
import qualified Data.List as List
import Language.Haskell.TH.Quote (QuasiQuoter(..))
import Language.Haskell.TH.Syntax (Exp(..), Pat(..), Lit(..), newName)

import qualified Parse.Primitives as P



-- KEYWORD


keyword :: QuasiQuoter
keyword =
  QuasiQuoter
    { quoteExp  = keywordHelper
    , quotePat  = \_ -> fail "cannot use [keyword|...|] as a pattern"
    , quoteType = \_ -> fail "cannot use [keyword|...|] as a type"
    , quoteDec  = \_ -> fail "cannot use [keyword|...|] as a declaration"
    }
  where
    keywordHelper chars =
      case List.length chars of
        2  -> call 'P.k2  chars
        3  -> call 'P.k3  chars
        4  -> call 'P.k4  chars
        5  -> call 'P.k5  chars
        6  -> call 'P.k6  chars
        7  -> call 'P.k7  chars
        8  -> call 'P.k8  chars
        9  -> call 'P.k9  chars
        10 -> call 'P.k10 chars
        11 -> call 'P.k11 chars
        12 -> call 'P.k12 chars
        n  -> fail $ "cannot handle keywords of length " ++ show n

    call func args =
      do  x <- newName "x"
          f <- foldM apply (VarE func) args
          pure $ LamE [VarP x] (f `AppE` VarE x)

    apply func char =
      do  letter <- toLetter char
          pure $ func `AppE` LitE (IntegerL (fromIntegral letter))

    toLetter char =
      case Char.ord char of
        n | 0x41 <= n && n <= 0x5A -> pure n
          | 0x61 <= n && n <= 0x7A -> pure n
          | otherwise              -> fail "only ASCII upper and lower letters are allowed"
