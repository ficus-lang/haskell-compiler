-- For this check only: the compiler's Name is a hand written kernel module.
module AST.Prim.Name where


newtype Name = Name String
  deriving (Eq, Ord)
