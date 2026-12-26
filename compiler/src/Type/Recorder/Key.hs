-- Firmiana: how the type recorder (Type.Recorder) identifies a node: by its source region and its kind, a definition by
-- the region of its name and the name.  Apart from Type.Recorder because the store of the type checker (Type.Store)
-- holds the recorded maps.
module Type.Recorder.Key
  ( Key(..)
  , DefKey(..)
  )
  where


import Data.Word (Word64)

import qualified AST.Prim.Name as N



-- start position, end position (packed row/column), "E:" or "P:" plus constructor name
data Key = Key !Word64 !Word64 String
  deriving (Eq, Ord, Show)


-- region of the defined name, and the name
data DefKey = DefKey !Word64 !Word64 N.Name
  deriving (Eq, Ord)
