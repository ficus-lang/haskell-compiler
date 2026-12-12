{-# LANGUAGE LambdaCase #-}
-- | Operator fixities. The GHC parser nests every operator chain to the left; the renamer fixes that later, so it is
-- done again here.
module T5.Fixity (OpTree(..), opTree, opName, unknownOperators) where

import qualified Data.Map.Strict as Map

import GHC.Hs
import GHC.Types.Fixity (Fixity(..), FixityDirection(..))
import GHC.Types.Name.Occurrence (occNameString)
import GHC.Types.Name.Reader (rdrNameOcc)
import GHC.Types.SrcLoc

import T5.Front
import T5.Project


data OpTree
  = Leaf (LHsExpr GhcPs)
  | Node OpTree (LHsExpr GhcPs) OpTree
  | NegTree OpTree


data Tok = TExp (LHsExpr GhcPs) | TOp (LHsExpr GhcPs) (Int, FixityDirection) | TNeg


-- | The operator's occurrence name, when the expression is a plain name.
opName :: LHsExpr GhcPs -> Maybe String
opName (L _ o) = case o of
  HsVar _ n -> Just (occNameString (rdrNameOcc (unLoc n)))
  _ -> Nothing


opTree :: Project -> Hie -> LHsExpr GhcPs -> OpTree
opTree p hie top = case flatten top [] of
  toks -> case parseNeg (-1, InfixN) toks of (t, _) -> t
  where
    flatten (L l e) rest = case e of
      OpApp _ a o b -> flatten a (TOp o (fixityOf p hie o) : operand b rest)
      _ -> operand (L l e) rest
    operand (L l e) rest = case e of
      NegApp _ x _ -> TNeg : TExp x : rest
      _ -> TExp (L l e) : rest

    -- the resolution algorithm of the Haskell report, section 10.6
    parseNeg op1 = \case
      TNeg : rest -> let (r, rest') = parseNeg (6, InfixL) rest in parse1 op1 (NegTree r) rest'
      TExp e : rest -> parse1 op1 (Leaf e) rest
      _ -> (Leaf top, [])
    parse1 _ e1 [] = (e1, [])
    parse1 op1@(prec1, fix1) e1 toks@(TOp o (prec2, fix2) : rest)
      | prec1 > prec2 || (prec1 == prec2 && fix1 == InfixL) || (prec1 == prec2 && fix2 /= InfixR) = (e1, toks)
      | otherwise = let (r, rest') = parseNeg (prec2, fix2) rest in parse1 op1 (Node e1 o r) rest'
    parse1 _ e1 toks = (e1, toks)


fixityOf :: Project -> Hie -> LHsExpr GhcPs -> (Int, FixityDirection)
fixityOf p hie o@(L l _) = case opName o of
  Nothing -> (9, InfixL)
  Just s -> case identAt hie (posOf (locA l)) s >>= qname . idName of
    Just q | Just (Fixity _ n d) <- Map.lookup q (prFixity p) -> (n, d)
    _ -> Map.findWithDefault (9, InfixL) s standard


-- | Symbolic library operators that are not in the table (for the report; GHC's default, infixl 9, is used).
unknownOperators :: [String] -> [String]
unknownOperators = filter (`Map.notMember` standard)


standard :: Map.Map String (Int, FixityDirection)
standard = Map.fromList $ concat
  [ r 9 ["."]
  , l 9 ["!!", "!", "!?", "\\\\", "//"]
  , r 8 ["^", "^^", "**"]
  , l 8 ["shiftL", "shiftR", "unsafeShiftL", "unsafeShiftR", "shift", "rotate", "rotateL", "rotateR"]
  , l 7 ["*", "/", "div", "mod", "rem", "quot", "divMod", "quotRem", "%", ".&."]
  , r 7 ["<.>"]
  , l 6 ["+", "-", "xor"]
  , r 6 ["<>", "<+>"]
  , r 5 [":", "++", ":|", "</>", "<$$>"]
  , l 5 [".|."]
  , n 4 ["==", "/=", "<", "<=", ">", ">=", "elem", "notElem"]
  , l 4 ["<$>", "<$", "$>", "<*>", "*>", "<*", "<**>"]
  , r 3 ["&&"]
  , l 3 ["<|>"]
  , r 2 ["||"]
  , l 1 [">>", ">>=", "&", "<&>"]
  , r 1 ["=<<", ">=>", "<=<"]
  , r 0 ["$", "$!", "seq", "deepseq", "$!!"]
  , l 0 ["on"]
  -- GHC.Prim; the other primitives have none (infixl 9 in backquotes)
  , l 7 ["*#", "*##", "/##"]
  , l 6 ["+#", "-#", "+##", "-##"]
  , n 4 [ o ++ h | o <- ["==", "/=", "<", "<=", ">", ">="], h <- ["#", "##"] ]
  ]
  where
    r, l, n :: Int -> [String] -> [(String, (Int, FixityDirection))]
    r k = map (\s -> (s, (k, InfixR)))
    l k = map (\s -> (s, (k, InfixL)))
    n k = map (\s -> (s, (k, InfixN)))
