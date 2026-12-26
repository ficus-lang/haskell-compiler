-- | CASE-sw: a `case` whose branches test the top-level constructor of the scrutinee becomes `switch` on the tag, read
-- once, instead of the if/else chain that re-reads it in every branch (docs/CASE-SWITCH.md has the measurements: GCC
-- keeps the chain a linear sequence of compares at every size, Clang and wasm32 already make a table of it).
--
-- Shape, for a scrutinee `s` of class CRef (tag in the header) or CEnum (the value is the tag):
--
-- >  switch (TAG) {
-- >    case K: {                      -- one per constructor, in the order of its first branch
-- >      if (SUB1) { A } else {       -- the branches of K keep their order; their tests are the sub-pattern tests only
-- >        { B }                      -- a branch with no sub-pattern test ends the chain of K
-- >      }
-- >      break;
-- >    }
-- >    default:
-- >    d_s: {                         -- the catch-all branch (wildcard or variable), else FMN_UNREACHABLE()
-- >      ...
-- >      break;
-- >    }
-- >  }
--
-- A chain of K whose last branch has sub-pattern tests falls to the catch-all with `goto d_s` (the label is written only
-- when some case jumps to it), or to FMN_UNREACHABLE() when there is none: Elm's first-match order is kept, as no branch
-- of another constructor can match a value with tag K and nothing after a catch-all branch is reachable.
-- Applies when 3 or more branches before the first catch-all test a constructor at the top (through aliases); Bool has
-- two constructors and no sub-patterns, so it never qualifies; literals, String, lists, tuples and records stay chains.
-- The same C serves native and WASM: with -fno-jump-tables (W4b) wasm32 code of the switch equals that of the chain up
-- to 60 constructors and is faster at 200, so there is no WASM threshold. `FIRMIANA_NO_CASESW=1` turns it off.
module Firmiana.Mono.CaseSwitch
  ( Plan(..)
  , plan
  , tagExpr
  , pragmaMark
  , gccPragma
  , emitSwitch
  )
  where


import qualified Data.List as List
import System.Environment (lookupEnv)
import System.IO.Unsafe (unsafePerformIO)

import Firmiana.Mono.Class (Class(..))
import Firmiana.Mono.Ir (MPat(..), MPatNode(..))


-- | the constructor groups (tag, branch indices in source order) and the catch-all branch, if any
data Plan = Plan { pGroups :: [(Int, [Int])], pCatchAll :: Maybe Int }
  deriving (Show)


{-# NOINLINE switchOn #-}
switchOn :: Bool
switchOn = unsafePerformIO (fmap (/= Just "1") (lookupEnv "FIRMIANA_NO_CASESW"))


minBranches :: Int
minBranches = 3


-- | the top-level constructor tag a pattern tests (Just tag), a catch-all (Nothing), or neither (Left ())
top :: MPat -> Either () (Maybe Int)
top (MPat _ node) =
  case node of
    PCtor _ tag _ -> Right (Just tag)
    PAlias q _ -> top q
    PWild -> Right Nothing
    PVar _ -> Right Nothing
    _ -> Left ()


-- | the switch plan for a case on a scrutinee of class `cls` with these branch patterns, or Nothing for the chain
plan :: Class -> [MPat] -> Maybe Plan
plan cls pats
  | not switchOn || (cls /= CRef && cls /= CEnum) = Nothing
  | otherwise =
      do  tops <- either (const Nothing) Just (mapM top pats)
          let (ctorPart, rest) = break ((== Nothing) . snd) (zip [0 ..] tops)
              tagged = [ (i, t) | (i, Just t) <- ctorPart ]
              catchAll = case rest of { (i, _) : _ -> Just i; [] -> Nothing }
              order = List.nub (map snd tagged)
              groups = [ (t, [ i | (i, t') <- tagged, t' == t ]) | t <- order ]
          if length tagged >= minBranches then Just (Plan groups catchAll) else Nothing


-- | the line CGen writes before the functions; a program with a switch gets `gccPragma` in its place, any other none
pragmaMark :: String
pragmaMark = "/* CASESW_MARK */"


-- | B2: GCC makes a jump table of a switch, which loses to its own compare chain on an unpredictable tag up to about 90
-- constructors; without jump tables it makes a binary tree that is never slower than the chain (docs/CASE-SWITCH.md). Clang
-- makes a table of the chain too and the tree is slower there, so the pragma is for GCC only (tcc ignores unknown pragmas).
gccPragma :: [String]
gccPragma =
  [ "#if defined(__GNUC__) && !defined(__clang__)"
  , "#pragma GCC optimize (\"no-jump-tables\")     /* CASE-sw: a binary tree for the switches below, not a jump table */"
  , "#endif" ]


-- | the tag of the scrutinee temporary `s`, read once
tagExpr :: Class -> String -> String
tagExpr cls s = if cls == CEnum then s else "((fmn_hdr *)(" ++ s ++ "))->tag"


-- | write the switch of `plan` for the scrutinee temporary `s`. `arm top i` gives the conditions of branch i (without the
-- top-level tag test when `top`) and the action that writes its bindings and body. `indented` and `indentedFalls` are one
-- function at its two types (no rank 2 argument).
emitSwitch :: Monad m
           => (String -> m ()) -> (m () -> m ()) -> (m Bool -> m Bool) -> Class -> String -> Plan
           -> (Bool -> Int -> m ([String], m ())) -> m ()
emitSwitch emit indented indentedFalls cls s (Plan groups catchAll) arm =
  do  let label = "d_" ++ s
          suffix = if cls == CEnum then "" else "u"
      emit ("switch (" ++ tagExpr cls s ++ ") {")
      indented $
        do  js <- mapM (\(tag, is) ->
                    do  emit ("case " ++ show tag ++ suffix ++ ": {")
                        j <- indentedFalls (do { j <- chain label is; emit "break;"; return j })
                        emit "}"
                        return j) groups
            emit "default:"
            let used = or js
            emit (if used then label ++ ": {" else "{")
            indented $
              do  case catchAll of
                    Nothing -> emit "FMN_UNREACHABLE();"
                    Just i -> do { (_, body) <- arm False i; body }
                  emit "break;"
            emit "}"
      emit "}"
  where
    -- the branches of one constructor; True when the chain may fall to the catch-all through the goto
    chain label is =
      case is of
        [] ->
          case catchAll of
            Nothing -> emit "FMN_UNREACHABLE();" >> return False
            Just _ -> emit ("goto " ++ label ++ ";") >> return True
        i : more ->
          do  (conds, body) <- arm True i
              if null conds
                then do { emit "{"; indented body; emit "}"; return False }
                else
                  do  emit ("if (" ++ List.intercalate " && " conds ++ ") {")
                      indented body
                      emit "} else {"
                      j <- indentedFalls (chain label more)
                      emit "}"
                      return j

