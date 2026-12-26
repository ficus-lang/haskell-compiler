-- Firmiana (T5-A4): the union find lives in the store of the type checker (Type.Store); this module keeps Elm's name for it.
module Type.UnionFind
  ( Point
  , fresh
  , union
  , equivalent
  , redundant
  , get
  , set
  , modify
  )
  where


import Type.Store
