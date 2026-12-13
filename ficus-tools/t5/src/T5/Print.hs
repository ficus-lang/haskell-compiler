{-# LANGUAGE LambdaCase #-}
-- | The deterministic printer: elm-format's layout, one line where it fits in 110 columns. Locals get their names here:
-- Elm forbids shadowing, so a name already in scope (or taken by the module's top level) gets a suffix.
module T5.Print (Names(..), printTop, printType, refText) where

import Data.Char (isControl, isDigit, isPrint, ord)
import Data.List (intercalate, isInfixOf)
import qualified Data.Map.Strict as Map
import qualified Data.Set as Set
import Numeric (showHex)

import T5.Fic
import T5.Names (defaultExposed, mangle)


-- | What the printer must know about the module: its top level values, types and constructors.
data Names = Names { nmTops :: Set.Set String, nmTypes :: Set.Set String }


type Scope = (Map.Map Int String, Set.Set String)   -- names of locals, names taken


width :: Int
width = 110


-- names of Basics that the rules write unqualified; a local must not capture them
reserved :: Set.Set String
reserved = Set.fromList ["not", "max", "min", "compare", "abs", "negate", "identity", "always", "never"]


emptyScope :: Names -> Scope
emptyScope nm = (Map.empty, Set.union reserved (nmTops nm))


bind :: Scope -> [Loc] -> Scope
bind = foldl $ \(m, used) l ->
  let free n | n `Set.member` used = free (next n)
             | otherwise = n
      next n = case span isDigit (reverse n) of
        (d@(_ : _), '_' : r) -> reverse r ++ "_" ++ show (read (reverse d) + 1 :: Int)
        _ -> n ++ "_1"
      name = free (mangle (locBase l))
  in (Map.insert (locId l) name m, Set.insert name used)


nameOf :: Scope -> Loc -> String
nameOf (m, _) l = Map.findWithDefault ("t5_UNBOUND_" ++ mangle (locBase l)) (locId l) m



-- REFERENCES


refText :: Names -> Ref -> String
refText nm (Ref home qual name) = case qual of
  Just q | home /= "" -> q ++ "." ++ name
  _ | defaultExposed home name, taken -> home ++ "." ++ name
    | otherwise -> name
  where taken = name `Set.member` nmTops nm || name `Set.member` nmTypes nm



-- BLOCKS


type Block = [String]


indent :: Int -> Block -> Block
indent n = map (\l -> if null l then l else replicate n ' ' ++ l)


-- | Put text before the first line; the other lines move right with it.
hang :: String -> Block -> Block
hang s = \case
  [] -> [s]
  l : ls -> (s ++ l) : indent (length s) ls


fits :: Int -> String -> Bool
fits col s = col + length s <= width


single :: Block -> Maybe String
single = \case { [l] -> Just l; _ -> Nothing }


paren :: Block -> Block
paren = \case
  [l] -> ["(" ++ l ++ ")"]
  ls -> close (hang "(" ls)
  where close ls = ls ++ [")"]



-- EXPRESSIONS


-- | Elm's operators: precedence and associativity.
fixity :: String -> (Int, Char)
fixity o = case o of
  "<|" -> (0, 'r'); "|>" -> (0, 'l')
  "||" -> (2, 'r'); "&&" -> (3, 'r')
  "==" -> (4, 'n'); "/=" -> (4, 'n'); "<" -> (4, 'n'); ">" -> (4, 'n'); "<=" -> (4, 'n'); ">=" -> (4, 'n')
  "++" -> (5, 'r'); "::" -> (5, 'r')
  "+" -> (6, 'l'); "-" -> (6, 'l')
  "*" -> (7, 'l'); "/" -> (7, 'l'); "//" -> (7, 'l')
  "^" -> (8, 'r'); "<<" -> (9, 'l'); ">>" -> (9, 'r')
  _ -> (9, 'l')


-- | Precedence of an expression: 11 an atom, 10 an application, below that operators; -1 for forms that extend as far
-- right as they can.
prec :: Exp -> Int
prec = \case
  Local _ -> 11
  Var _ -> 11
  Num s -> if take 1 s == "-" then 9 else 11
  Str _ -> 11
  Chr _ -> 11
  Tup _ -> 11
  Lst _ -> 11
  Rec _ -> 11
  Upd _ _ -> 11
  Get _ _ -> 11
  Acc _ -> 11
  Op _ -> 11
  App _ _ -> 10
  Hole _ -> 10
  Neg _ -> 9
  Bin o _ _ -> fst (fixity o)
  _ -> -1


expr :: Names -> Scope -> Int -> Exp -> Block
expr nm sc col e = case e of
  Local l -> [nameOf sc l]
  Var r -> [refText nm r]
  Num s -> [s]
  Str s -> [string s]
  Chr c -> [char c]
  Op o -> ["(" ++ o ++ ")"]
  Acc f -> ["." ++ f]
  Get r f -> case arg' 11 r of
    [l] -> [l ++ "." ++ f]
    ls -> init ls ++ [last ls ++ "." ++ f]
  Neg a -> hang "-" (arg' 10 a)
  Tup [] -> ["()"]
  Tup as -> listing "(" ")" (map (go 2) as)
  Lst [] -> ["[]"]
  Lst as -> listing "[" "]" (map (go 2) as)
  Rec [] -> ["{}"]
  Rec fs -> listing "{" "}" [ field n x | (n, x) <- fs ]
  Upd r fs -> update r fs
  App f as ->
    let f' = arg' 10 f
        as' = map (arg (col + 4) 11) as
    in case (single f', mapM single as') of
      (Just h, Just xs) | one <- unwords (h : xs), fits col one -> [one]
      _ -> f' ++ concatMap (indent 4) as'
  Bin "<|" a b ->
    let a' = side "<|" 'l' a
        -- Elm does not mix `<|` and `|>`: a `|>` chain on the right gets parentheses (T5-E1)
        b' = case b of
          Bin o _ _ | fixity o == (0, 'l') -> paren (go 5 b)
          _ -> go 4 b
    in case (b, single a') of
      (Lam ps body, Just l) | heads <- unwords (l : "<|" : ["\\" ++ unwords (map (pat nm inner 11) ps) ++ " ->"]), fits col heads, length b' > 1 ->
          heads : indent 4 (expr nm inner (col + 4) body)
        where inner = bind sc (concatMap patVars ps)
      (_, Just l) | Just r <- single b', fits col (l ++ " <| " ++ r) -> [l ++ " <| " ++ r]
      _ -> init a' ++ [last a' ++ " <|"] ++ indent 4 b'
  Bin {} ->
    let parts = chain e
        one = fmap unwords (mapM (\(o, b) -> fmap (\l -> if null o then l else o ++ " " ++ l) (single b)) parts)
    in case one of
      Just l | fits col l -> [l]
      _ -> case parts of
        (_, b) : rest -> b ++ concat [ indent 4 (hang (o ++ " ") x) | (o, x) <- rest ]
        [] -> []
  Lam ps b ->
    let inner = bind sc (concatMap patVars ps)
        h = "\\" ++ unwords (map (pat nm inner 11) ps) ++ " ->"
        b' = expr nm inner (col + 4) b
    in case single b' of
      Just l | fits col (h ++ " " ++ l) -> [h ++ " " ++ l]
      _ -> h : indent 4 b'
  If c a b -> ifs "if " c a b
  Case s as ->
    let s' = go 5 s
        h = case single s' of
          Just l | fits col ("case " ++ l ++ " of") -> ["case " ++ l ++ " of"]
          _ -> "case" : indent 4 s' ++ ["of"]
        arm (p, b) = let inner = bind sc (patVars p) in (pat nm inner 0 p ++ " ->") : indent 4 (expr nm inner (col + 8) b)
    in h ++ indent 4 (intercalate [""] (map arm as))
  Let ds b ->
    let inner = bind sc (concatMap decVars ds)
    in ["let"] ++ indent 4 (intercalate [""] (map (dec nm inner (col + 4)) ds)) ++ ["in"] ++ expr nm inner col b
  -- R9 in the addendum's layout: the rest of the block below, at the same indent
  Bind c m p b ->
    let inner = bind sc (patVars p)
        l = expr nm sc col (App c [m])
        lam = " <| \\" ++ pat nm inner 11 p ++ " ->"
    in init l ++ [last l ++ lam] ++ expr nm inner col b
  Hop _ -> ["t5_HOP"]
  Hole i -> ["t5_UNMAPPED (Debug.todo " ++ string (holeText i) ++ ")"]
  where
    go n = expr nm sc (col + n)
    arg' = arg col
    arg c p x | prec x >= p = expr nm sc c x
              | otherwise = paren (expr nm sc (c + 1) x)
    side o which x =
      let (p, assoc) = fixity o
          q = prec x
          -- an operator of the same precedence but the other associativity (`<|` in `|>`) cannot go without parentheses
          same = case x of { Bin o' _ _ -> snd (fixity o') == assoc; _ -> True }
          ok = q > p || (q == p && assoc == which && same)
      in if ok then go 0 x else paren (go 1 x)

    -- a chain of operators of one precedence, as elm-format breaks it: one operand per line
    chain x = case x of
      Bin o a b | o /= "<|" ->
        let (p, assoc) = fixity o
            left = case a of
              Bin o' _ _ | assoc == 'l', fixity o' == (p, assoc) -> chain a
              _ -> [("", operand o 'l' a)]
            right = case b of
              Bin o' _ _ | assoc == 'r', fixity o' == (p, assoc) -> case chain b of
                (_, f) : rest -> (o, f) : rest
                [] -> []
              _ -> [(o, operand o 'r' b)]
        in left ++ right
      _ -> [("", go 0 x)]
    operand o which x = case x of
      -- a lambda, `case` and so on as the last operand still gets parentheses
      _ -> side o which x

    field n x = case expr nm sc (col + 4) x of
      [l] | fits col (n ++ " = " ++ l) -> [n ++ " = " ++ l]
      ls -> (n ++ " =") : indent 4 ls
    update r fs =
      let r' = concat (take 1 (arg' 11 r))
          fs' = [ field n x | (n, x) <- fs ]
      in case mapM single fs' of
        Just xs | one <- "{ " ++ r' ++ " | " ++ intercalate ", " xs ++ " }", fits col one -> [one]
        _ -> ["{ " ++ r'] ++ concat [ indent 4 (hang s f) | (s, f) <- zip ("| " : repeat ", ") fs' ] ++ ["}"]
    listing open close bs = case mapM single bs of
      Just xs | one <- open ++ " " ++ intercalate ", " xs ++ " " ++ close, fits col one -> [one]
      _ -> concat [ hang (s ++ " ") b | (s, b) <- zip (open : repeat ",") bs ] ++ [close]
    ifs kw c a b =
      let c' = go 3 c
          h = case single c' of
            Just l | fits col (kw ++ l ++ " then") -> [kw ++ l ++ " then"]
            _ -> init' kw : indent 4 c' ++ ["then"]
      in h ++ indent 4 (go 4 a) ++ [""] ++ case b of
        If c2 a2 b2 -> ifs "else if " c2 a2 b2
        _ -> "else" : indent 4 (go 4 b)
    init' s = reverse (drop 1 (reverse s))


dec :: Names -> Scope -> Int -> Dec -> Block
dec nm sc col = \case
  Fun l t ps b ->
    let inner = bind sc (concatMap patVars ps)
        n = nameOf sc l
    in maybe [] (signatureLines nm col n) t ++ [unwords (n : map (pat nm inner 11) ps) ++ " ="] ++ indent 4 (expr nm inner (col + 4) b)
  Destr p b -> (pat nm sc (case p of { PCon _ (_ : _) -> 11; PCons _ _ -> 11; PAs _ _ -> 11; _ -> 0 }) p ++ " =") : indent 4 (expr nm sc (col + 4) b)


holeText :: Issue -> String
holeText i = "T5 " ++ kind ++ " " ++ isRule i ++ " " ++ isWhat i ++ " at line " ++ show l ++ ":" ++ show c
  where
    (l, c, _, _) = isPos i
    kind = case isKind i of { Pending -> "PENDING"; _ -> "UNMAPPED" }


string :: String -> String
string s = "\"" ++ concatMap (escape '"') s ++ "\""

char :: Char -> String
char c = "'" ++ escape '\'' c ++ "'"

escape :: Char -> Char -> String
escape q c
  | c == q || c == '\\' = ['\\', c]
  | c == '\n' = "\\n"
  | c == '\r' = "\\r"
  | c == '\t' = "\\t"
  | isControl c || not (isPrint c) = "\\u{" ++ pad (showHex (ord c) "") ++ "}"
  | otherwise = [c]
  where pad h = replicate (4 - length h) '0' ++ h



-- PATTERNS


-- | Patterns are always on one line.
pat :: Names -> Scope -> Int -> Pat -> String
pat nm sc p0 = go p0
  where
    go p = \case
      PVar l -> nameOf sc l
      PWild -> "_"
      PCon r [] -> refText nm r
      PCon r ps -> par (p > 10) (unwords (refText nm r : map (go 11) ps))
      PTup [] -> "()"
      PTup ps -> "( " ++ intercalate ", " (map (go 0) ps) ++ " )"
      PLst [] -> "[]"
      PLst ps -> "[ " ++ intercalate ", " (map (go 0) ps) ++ " ]"
      PCons a b -> par (p > 5) (go 6 a ++ " :: " ++ go 5 b)
      PNum s -> s
      PStr s -> string s
      PChr c -> char c
      PAs q l -> par (p > 0) (go 11 q ++ " as " ++ nameOf sc l)
      PView _ _ -> "T5_VIEW"
      PHole _ -> "T5_UNMAPPED"
    par b s = if b then "(" ++ s ++ ")" else s



-- TYPES


printType :: Names -> Int -> Typ -> String
printType nm p = \case
  TVar v -> v
  TCon r [] -> refText nm r
  TCon r as -> par (p > 1) (unwords (refText nm r : map (printType nm 2) as))
  TFun a b -> par (p > 0) (printType nm 1 a ++ " -> " ++ printType nm 0 b)
  TTup [] -> "()"
  TTup as -> "( " ++ intercalate ", " (map (printType nm 0) as) ++ " )"
  TRec fs -> "{ " ++ intercalate ", " [ f ++ " : " ++ printType nm 0 t | (f, t) <- fs ] ++ " }"
  THole _ -> "T5_UNMAPPED"
  where par b s = if b then "(" ++ s ++ ")" else s


signatureLines :: Names -> Int -> String -> Typ -> Block
signatureLines nm col n t
  | fits col one = [one]
  | otherwise = (n ++ " :") : indent 4 (zipWith (++) ("" : repeat "-> ") (parts t))
  where
    one = n ++ " : " ++ printType nm 0 t
    parts = \case
      TFun a b -> printType nm 1 a : parts b
      u -> [printType nm 0 u]



-- DECLARATIONS


printTop :: Names -> Top -> Block
printTop nm = \case
  TopFun n t ps b -> maybe [] (signatureLines nm 0 n) t ++ function n ps b
  TopAlias n vs (TRec fs) | long n vs fs ->
    (unwords ("type alias" : n : vs) ++ " =") : indent 4 ([ s ++ f ++ " : " ++ printType nm 0 t | (s, (f, t)) <- zip ("{ " : repeat ", ") fs ] ++ ["}"])
  TopAlias n vs t -> [unwords ("type alias" : n : vs) ++ " =", "    " ++ printType nm 0 t]
  TopType n vs cs derives members ->
    unwords ("type" : n : vs)
      : [ "    " ++ s ++ " " ++ unwords (c : map (printType nm 2) ts) | (s, (c, ts)) <- zip ("=" : repeat "|") cs ]
      ++ if null derives && null members then [] else
           "    where" : indent 8 (intercalate [""] ([ ["derive " ++ intercalate ", " derives] | not (null derives) ] ++ map member members))
  TopHole i -> ["-- " ++ holeText i, hiddenName i ++ " =", "    t5_UNMAPPED (Debug.todo " ++ string (holeText i) ++ ")"]
  where
    function = functionIn nm
    functionIn nm' n ps b =
      let sc = bind (emptyScope nm') (concatMap patVars ps)
      in (unwords (n : map (pat nm' sc 11) ps) ++ " =") : indent 4 (expr nm' sc 4 b)
    -- inside a type's members their names mean the members: `compare` of another type is `Basics.compare`
    member (Member n t ps b) = signatureLines nm 8 n t ++ functionIn nm { nmTops = Set.insert n (nmTops nm) } n ps b
    long n vs fs = length fs > 3 || not (fits 4 (printType nm 0 (TRec fs))) || any (`isInfixOf` n) ["\n"] || length vs > 8
    hiddenName i = let (l, c, _, _) = isPos i in "t5_unmapped_" ++ show l ++ "_" ++ show c
