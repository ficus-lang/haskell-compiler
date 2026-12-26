{-# OPTIONS_GHC -Wall #-}
{-# LANGUAGE PatternGuards #-}
module Firmiana.Mono.KeepCheck
  ( keepCheck
  )
  where


-- REUSE-2, slice 2c: the check of the keep lists of `MReuse` (Firmiana.Mono.Keep), on the program that goes to the C generator. It uses
-- nothing of Firmiana.Mono.Keep: it holds on to the pattern that matched the token's cell and compares each kept field with it.
--
-- An entry i of a keep list says that the cell already holds argument i of the application. That is accepted only when
--
--   * the token is the cell of a variable that an enclosing case matched with a constructor or `::` pattern (or of a named inner cell
--     of that pattern), and the application has the field classes of that pattern;
--   * the pattern has at i a variable and the argument is that variable, which nothing has bound again since the match; or both are
--     the same number, character or enumeration constant.
--
-- The entry -1 (the header) is accepted only when the constructor of the pattern is the one that is built. Each entry may occur once. A field that
-- is not on the list although it could be is no fault: it is written again.


import qualified Data.List as List
import qualified Data.Map.Strict as Map
import Firmiana.Mono.Class
import Firmiana.Mono.Free (patBinders)
import Firmiana.Mono.Ir
import Firmiana.Mono.Reuse (appCell)


-- a matched cell: its pattern, and the number of the binding step that made it
data Match = Match MPat Int


-- the matches of the variables, those of the tokens, the last binding step of each name, and the number of steps so far
data Known = Known (Map.Map String Match) (Map.Map String Match) (Map.Map String Int) Int


-- | the messages for the wrong keep lists of a body
keepCheck :: MExpr -> [String]
keepCheck body = if keeps body then walk (Known Map.empty Map.empty Map.empty 0) body else []
  where
    keeps e = case mNode e of { MReuse _ (_ : _) _ -> True; _ -> any keeps (children e) }


walk :: Known -> MExpr -> [String]
walk known@(Known cells tokens steps now) e =
  case mNode e of
    MReuse t kept x -> (if null kept then [] else wrong t kept (Map.lookup t tokens) steps x) ++ walk known x
    MLetVal n v b -> walk known v ++ walk (rebound [n] known) b
    MCase s bs ->
      walk known s ++ concat [ walk (enter s p (rebound (map fst (patBinders p)) known)) b | (p, b) <- bs ]
    MLam ps b -> walk (rebound (map fst ps) known) b
    MSpec s _ _ (Just t) b ->
      let tokens' =
            case Map.lookup s cells of
              Just (Match p step) | not (stale steps step s) -> Map.insert t (Match p step) tokens
              _ -> Map.delete t tokens
      in walk (Known cells tokens' steps now) b
    _ -> concatMap (walk known) (children e)


rebound :: [String] -> Known -> Known
rebound ns (Known cells tokens steps now) =
  Known cells tokens (foldr (\n m -> Map.insert n (now + 1) m) steps ns) (now + 1)


-- was the name bound again after that step?
stale :: Map.Map String Int -> Int -> String -> Bool
stale steps step n = case Map.lookup n steps of { Just k -> k > step; Nothing -> False }


-- the variables that the match on `s` says something about: `s`, and the names that the pattern gives to cells in it
enter :: MExpr -> MPat -> Known -> Known
enter s p (Known cells tokens steps now) =
  Known (foldr (\(n, q) m -> Map.insert n (Match q now) m) cells (whole ++ aliases p)) tokens steps now
  where
    whole = case mNode s of { MLocal n -> if n `elem` map fst (patBinders p) then [] else [(n, p)]; _ -> [] }
    aliases q =
      case mpNode q of
        PAlias r n -> (n, r) : aliases r
        PCtor _ _ rs -> concatMap aliases rs
        PCons h t -> aliases h ++ aliases t
        PTuple rs -> concatMap aliases rs
        _ -> []


wrong :: String -> [Int] -> Maybe Match -> Map.Map String Int -> MExpr -> [String]
wrong t kept match steps x =
  case match of
    Nothing -> [ "the keep list of the reuse token " ++ t ++ ", whose cell no enclosing case matched" ]
    Just (Match p step) ->
      case (cellPattern p, mNode x) of
        (Just (tag, ps), MCall h args)
          | appCell x == Just (map (fieldClass . mpRep) ps), length args == length ps ->
              [ "the reuse of " ++ t ++ " keeps " ++ (if i == -1 then "the header" else "field " ++ show i) ++ ", which its cell does not hold"
              | i <- kept, not (if i == -1 then tag == builds h else i >= 0 && i < length ps && holds (stale steps step) (ps !! i) (args !! i)) ]
              ++ [ "the reuse of " ++ t ++ " keeps a field twice" | length (List.nub kept) /= length kept ]
        _ -> [ "the keep list of the reuse token " ++ t ++ " is for an object with other fields than its cell" ]
  where
    builds h = case mNode h of { MCtor _ k _ -> k; _ -> 1 }          -- 1: `::`


fieldClass :: Class -> Class
fieldClass c = case c of { CStruct _ -> CRef; _ -> c }


-- the constructor and the argument patterns
cellPattern :: MPat -> Maybe (Int, [MPat])
cellPattern p =
  case mpNode p of
    PCtor _ tag ps -> if null ps then Nothing else Just (tag, ps)
    PCons h t -> Just (1, [h, t])
    PAlias q _ -> cellPattern q
    _ -> Nothing


-- does a field that matched `q` hold the value of the argument? (`again`: was the name bound again since the match?)
holds :: (String -> Bool) -> MPat -> MExpr -> Bool
holds again q a =
  case mNode a of
    MDup _ b -> holds again q b
    _ -> mRep a == mpRep q && fieldClass (mpRep q) == mpRep q && value (mpNode q) (mNode a)
  where
    value pat arg =
      case (pat, arg) of
        (PAlias r _, _) -> value (mpNode r) arg
        (PVar v, MLocal n) -> v == n && not (again v)
        (PLit (LInt i), MLit (LInt j)) -> i == j
        (PLit (LChar i), MLit (LChar j)) -> i == j
        (PCtor _ i ps, MCtor _ j _) -> mpRep q == CEnum && null ps && i == j
        _ -> False
