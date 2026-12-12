{-# LANGUAGE LambdaCase #-}
-- | The Ficus syntax tree the rules build. Locals carry GHC's unique, so no rule can capture a name by accident; the
-- names that are printed are chosen at the end ('T5.Print').
module T5.Fic where

import qualified Data.Map.Strict as Map
import qualified Data.Set as Set

import T5.Front (Pos)


data Loc = Loc { locId :: Int, locBase :: String }
  deriving (Show)

instance Eq Loc where a == b = locId a == locId b
instance Ord Loc where compare a b = compare (locId a) (locId b)


-- | A top level name: the Ficus module that defines it ("" for the module being translated) and how the source
-- qualified it.
data Ref = Ref { refHome :: String, refQual :: Maybe String, refName :: String }
  deriving (Eq, Ord, Show)


data Kind
  = Unmapped    -- ^ no rule covers it: a design question
  | Pending     -- ^ a rule of section 3 covers it, but the rule is not implemented yet
  | Note        -- ^ translated, but worth a look
  deriving (Eq, Ord, Show)


data Issue = Issue { isKind :: Kind, isRule :: String, isWhat :: String, isPos :: Pos }
  deriving (Eq, Ord, Show)


data Exp
  = Local Loc
  | Var Ref                  -- ^ a value or a constructor
  | Num String
  | Str String
  | Chr Char
  | App Exp [Exp]
  | Bin String Exp Exp
  | Neg Exp
  | Op String                -- ^ an operator as a function
  | Lam [Pat] Exp
  | If Exp Exp Exp
  | Case Exp [(Pat, Exp)]
  | Let [Dec] Exp
  | Tup [Exp]                -- ^ () and tuples
  | Lst [Exp]
  | Rec [(String, Exp)]
  | Upd Exp [(String, Exp)]
  | Get Exp String
  | Acc String
  | Hop Int                  -- ^ only during translation: fall through to the next alternative (R6)
  | Hole Issue
  deriving (Eq, Show)


data Pat
  = PVar Loc
  | PWild
  | PCon Ref [Pat]
  | PTup [Pat]
  | PLst [Pat]
  | PCons Pat Pat
  | PNum String
  | PStr String
  | PChr Char
  | PAs Pat Loc
  | PHole Issue
  deriving (Eq, Show)


data Dec
  = Fun Loc (Maybe Typ) [Pat] Exp
  | Destr Pat Exp
  deriving (Eq, Show)


data Typ
  = TVar String
  | TCon Ref [Typ]
  | TFun Typ Typ
  | TTup [Typ]
  | TRec [(String, Typ)]
  | THole Issue
  deriving (Eq, Show)


data Top
  = TopFun String (Maybe Typ) [Pat] Exp
  | TopType String [String] [(String, [Typ])] [String] [Member]   -- ^ name, variables, constructors, derived members, members
  | TopAlias String [String] Typ
  | TopHole Issue
  deriving (Eq, Show)


data Member = Member String Typ [Pat] Exp
  deriving (Eq, Show)



-- TRAVERSALS


-- | Direct subexpressions, rebuilt by a function.
mapE :: (Exp -> Exp) -> Exp -> Exp
mapE f = \case
  App g as -> App (f g) (map f as)
  Bin o a b -> Bin o (f a) (f b)
  Neg a -> Neg (f a)
  Lam ps b -> Lam ps (f b)
  If c a b -> If (f c) (f a) (f b)
  Case s as -> Case (f s) [ (p, f b) | (p, b) <- as ]
  Let ds b -> Let (map dec ds) (f b)
  Tup as -> Tup (map f as)
  Lst as -> Lst (map f as)
  Rec fs -> Rec [ (n, f e) | (n, e) <- fs ]
  Upd r fs -> Upd (f r) [ (n, f e) | (n, e) <- fs ]
  Get r n -> Get (f r) n
  e -> e
  where
    dec = \case
      Fun l t ps b -> Fun l t ps (f b)
      Destr p e -> Destr p (f e)


children :: Exp -> [Exp]
children = \case
  App g as -> g : as
  Bin _ a b -> [a, b]
  Neg a -> [a]
  Lam _ b -> [b]
  If c a b -> [c, a, b]
  Case s as -> s : map snd as
  Let ds b -> map decBody ds ++ [b]
  Tup as -> as
  Lst as -> as
  Rec fs -> map snd fs
  Upd r fs -> r : map snd fs
  Get r _ -> [r]
  _ -> []


decBody :: Dec -> Exp
decBody = \case { Fun _ _ _ b -> b; Destr _ b -> b }


universe :: Exp -> [Exp]
universe e = e : concatMap universe (children e)


size :: Exp -> Int
size = length . universe


patVars :: Pat -> [Loc]
patVars = \case
  PVar l -> [l]
  PCon _ ps -> concatMap patVars ps
  PTup ps -> concatMap patVars ps
  PLst ps -> concatMap patVars ps
  PCons a b -> patVars a ++ patVars b
  PAs p l -> patVars p ++ [l]
  _ -> []


decVars :: Dec -> [Loc]
decVars = \case { Fun l _ _ _ -> [l]; Destr p _ -> patVars p }


-- | Locals mentioned. A superset of the free variables: ids are unique, so binders inside do not matter.
locals :: Exp -> Set.Set Loc
locals e = Set.fromList [ l | Local l <- universe e ]


-- | Replace locals, without regard to binders: the ids are unique.
substE :: Map.Map Int Exp -> Exp -> Exp
substE s
  | Map.null s = id
  | otherwise = go
  where
    go = \case
      Local l -> Map.findWithDefault (Local l) (locId l) s
      e -> mapE go e


-- | Total and cheap: may be evaluated although Haskell would not have done so.
harmless :: Exp -> Bool
harmless = \case
  Local _ -> True
  Var _ -> True
  Num _ -> True
  Str _ -> True
  Chr _ -> True
  Op _ -> True
  Acc _ -> True
  Lam _ _ -> True
  App (Var r) as -> isConName (refName r) && all harmless as
  Bin o a b -> o `elem` ["+", "-", "*", "==", "/=", "<", ">", "<=", ">=", "&&", "||", "::", "++"] && harmless a && harmless b
  Neg a -> harmless a
  Tup as -> all harmless as
  Lst as -> all harmless as
  Rec fs -> all (harmless . snd) fs
  Get e _ -> harmless e
  _ -> False


isConName :: String -> Bool
isConName = \case { c : _ -> c >= 'A' && c <= 'Z'; _ -> False }
