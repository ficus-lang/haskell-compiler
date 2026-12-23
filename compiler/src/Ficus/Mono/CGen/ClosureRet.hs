{-# OPTIONS_GHC -Wall #-}
{-# LANGUAGE PatternGuards #-}
module Ficus.Mono.CGen.ClosureRet
  ( Sigs
  , signatures
  , sigOf
  , patchPrelude
  , descriptor
  , boxEntry
  , testedCall
  )
  where


-- CLO-RET slice 1 (docs/notes/CLO-RET.md): a closure whose result is a tuple or a record also has a typed entry that returns
-- the C struct, and a call of a function value with such a result tests for it:
--
--   fic_code { fn, arity, own, rsig, fnr, ownr }       (without counts: { fn, arity, rsig, fnr })
--
--   if (c->rsig == N) s = ((T (*)(fic_ref, fic_word, ..))c->fnr)(f, a0, ..);   else   s = the struct out of fic_ap<n>'s box
--
-- `rsig` numbers the pairs (arity, result class) for which the program has both a closure with such a result and a call of a
-- function value that expects it; 0 (every other initialiser) means no typed entry. Equal numbers mean one C type. `fn` is
-- the box of `fnr` by construction (boxEntry), so both ways give the same value. Arguments stay fic_word.
--
-- A program without such a pair gets the C of before, byte for byte; so does every program with FICUS_NO_CLORET=1.


import Control.Monad.State.Strict (gets)
import qualified Data.List as List
import qualified Data.Map.Strict as Map
import qualified Data.Set as Set
import System.Environment (lookupEnv)
import System.IO.Unsafe (unsafePerformIO)

import Ficus.Mono.Class
import Ficus.Mono.Ir
import Ficus.Mono.Layout
import qualified Ficus.Mono.MtMode as MtMode

import Ficus.Mono.CGen.Base (G(..), CG, emit, indented, fresh, isFunction)
import Ficus.Mono.CGen.Values (adaptOwn)


-- | the typed entries of a program: (number of arguments, result class) to rsig
type Sigs = Map.Map (Int, Class) Int


{-# NOINLINE cloRetOn #-}
cloRetOn :: Bool
cloRetOn = unsafePerformIO (fmap (/= Just "1") (lookupEnv "FICUS_NO_CLORET"))


-- the arity limit of the closure runtime (Closures.maxArity): longer closures are chains, which have no typed entry
maxTyped :: Int
maxTyped = 9


-- | a result that is returned as a C struct: a tuple or record of at most 8 words (the limit of rule 2, Ficus.Mono.Unbox)
typedResult :: Class -> Bool
typedResult c =
  case c of
    CStruct (_ : _) -> (List.foldl' place 0 (leavesOf c) + 7) `div` 8 <= (8 :: Int)
    _ -> False
  where
    place off leaf = let a = sizeOfLeaf leaf in ((off + a - 1) `div` a) * a + a
    sizeOfLeaf leaf =
      case leaf of
        CRef -> 8
        CI64 -> 8
        CF64 -> 8
        CU32 -> 4
        _ -> 1


-- | from the clones used as values and from all clones: the pairs with both a closure and a call
signatures :: Map.Map CloneId MDef -> [MDef] -> [MDef] -> Sigs
signatures clones closures defs
  | not cloRetOn = Map.empty
  | Set.null offered = Map.empty
  | otherwise = Map.fromList (zip (Set.toList (Set.intersection offered wanted)) [1 ..])
  where
    offered = Set.fromList [ (n, mdResult d) | d <- closures, let n = length (mdParams d), n <= maxTyped, typedResult (mdResult d) ]
    wanted = Set.fromList [ s | d <- defs, Just b <- [mdBody d], s <- calls b [] ]
    calls e acc =
      let rest = foldr calls acc (children e)
      in case unknownArgs e of
           Just args | typedResult (mRep e), length args <= maxTyped -> (length args, mRep e) : rest
           _ -> rest
    -- the arguments of a call of a function value (CGen.Expr: genExpr and `ficus:applyOwn`)
    unknownArgs e =
      case mNode e of
        MCall (MExpr _ (MKernel "ficus:applyOwn" _)) (_ : args) -> Just args
        MCall (MExpr _ (MKernel _ _)) _ -> Nothing
        MCall (MExpr _ (MCtor _ _ _)) _ -> Nothing
        MCall (MExpr _ (MGlobal c)) args
          | Just d <- Map.lookup c clones, isFunction d, length args == length (mdParams d) -> Nothing
        MCall _ args -> Just args
        _ -> Nothing


sigOf :: Int -> Class -> Sigs -> Maybe Int
sigOf n c = Map.lookup (n, c)


-- | the fields of `fic_code` in the prelude (runtime/fic_rt.h), and the zeros of the initialisers that go through
-- FIC_CODE_OWN0 (partial applications, closures of the runtime): rsig 0
patchPrelude :: String -> String
patchPrelude text =
  either (\e -> "#error \"" ++ e ++ "\"\n" ++ text) id $
    replaceOnce
      (unlines
        [ "typedef struct fic_code { void (*fn)(void); unsigned arity; void (*own)(void); } fic_code;"
        , "#define FIC_CODE_OWN0 , 0"
        , "#else"
        , "typedef struct fic_code { void (*fn)(void); unsigned arity; } fic_code;"
        , "#define FIC_CODE_OWN0"
        ])
      (unlines
        [ "typedef struct fic_code { void (*fn)(void); unsigned arity; void (*own)(void); unsigned rsig; void (*fnr)(void); void (*ownr)(void); } fic_code;   /* CLO-RET */"
        , "#define FIC_CODE_OWN0 , 0, 0, 0, 0"
        , "#else"
        , "typedef struct fic_code { void (*fn)(void); unsigned arity; unsigned rsig; void (*fnr)(void); } fic_code;   /* CLO-RET */"
        , "#define FIC_CODE_OWN0 , 0, 0"
        ])
      text


replaceOnce :: String -> String -> String -> Either String String
replaceOnce old new text =
  case breakOn text of
    Just (a, b) | Nothing <- breakOn b -> Right (a ++ new ++ b)
    _ -> Left "internal: ClosureRet.patchPrelude: the prelude has not exactly one fic_code"
  where
    n = length old
    breakOn = go []
      where
        go _ [] = Nothing
        go before s@(c : cs)
          | old `List.isPrefixOf` s = Just (reverse before, drop n s)
          | otherwise = go (c : before) cs


-- | the static `fic_code` of a closure; `own` is "0" or the second entry; `typed` the rsig and the typed entries
descriptor :: Sigs -> Bool -> String -> String -> Int -> String -> Maybe (Int, String, String) -> String
descriptor sigs rcMode name fn arity own typed =
  "static const fic_code " ++ name ++ " = { " ++ ptr fn ++ ", " ++ show arity ++ "u" ++ (if rcMode then ", " ++ own else "")
  ++ rest ++ " };"
  where
    ptr f = "(void (*)(void))" ++ f
    rest
      | Map.null sigs = ""
      | otherwise =
          case typed of
            Nothing -> ", 0, 0" ++ (if rcMode then ", 0" else "")
            Just (sig, fnr, ownr) ->
              ", " ++ show sig ++ "u, " ++ ptr fnr ++ (if rcMode then ", " ++ (if ownr == "0" then "0" else ptr ownr) else "")


-- | the entry `name` of the uniform ABI: the typed entry `typedName`, its struct put in a box (so `fn` = box of `fnr`)
boxEntry :: String -> String -> Int -> Class -> CG ()
boxEntry name typedName n res =
  do  let as = [ "a" ++ show i | i <- [0 .. n - 1] ]
      emit ("static fic_word " ++ name ++ "(fic_ref self" ++ concatMap (", fic_word " ++) as ++ ") {")
      indented $
        do  r <- fresh "rs"
            emit (classType res ++ " " ++ r ++ " = " ++ typedName ++ "(self" ++ concatMap (", " ++) as ++ ");")
            box <- adaptOwn res CRef r
            emit ("return fic_w_p(" ++ box ++ ");")
      emit "}"


-- | a call of the function value `h` (a variable) with the argument words `ws`, expecting the struct `cls`: the typed entry if the closure
-- has it, else `fallback` (the call of before). `own`: the call consumes the function value (fic_ap<n>_own).
testedCall :: Bool -> Class -> Int -> String -> [String] -> CG String -> CG String
testedCall own cls sig h ws fallback =
  do  mt <- gets gMt
      r <- fresh "cr"
      c <- fresh "cc"
      let fnType = classType cls ++ " (*)(fic_ref" ++ concatMap (const ", fic_word") ws ++ ")"
          call field = "((" ++ fnType ++ ")" ++ c ++ "->" ++ field ++ ")(" ++ List.intercalate ", " (h : ws) ++ ")"
      emit (classType cls ++ " " ++ r ++ ";")
      emit ("const fic_code *" ++ c ++ " = FIC_CLO(" ++ h ++ ")->code;")
      emit ("if (" ++ c ++ "->rsig == " ++ show sig ++ "u) {")
      indented $
        if own
          then
            -- as fic_ap<n>_own: a closure nobody else holds gives its captured values away, else it is dropped after the call
            do  emit ("if (" ++ h ++ "->tag == FIC_TAG_CLOSURE && " ++ MtMode.rcIsOne mt h ++ " && " ++ c ++ "->ownr != 0) " ++ r ++ " = " ++ call "ownr" ++ ";")
                emit ("else { " ++ r ++ " = " ++ call "fnr" ++ "; fic_drop(" ++ h ++ "); }")
          else emit (r ++ " = " ++ call "fnr" ++ ";")
      emit "} else {"
      indented $
        do  v <- fallback
            emit (r ++ " = " ++ v ++ ";")
      emit "}"
      return r
