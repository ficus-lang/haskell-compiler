{-# OPTIONS_GHC -Wall #-}
{-# LANGUAGE PatternGuards #-}
module Firmiana.JsElab.Operators
  ( Head(..)
  , applyHead
  , classify
  , opHead
  )
  where


-- Firmiana.JsElab: operators and Basics functions at types with members.


import Control.Monad (replicateM)
import qualified Data.Map as Map
import qualified AST.Canonical as Can
import qualified AST.Constraints as Constraints
import qualified AST.Members as Members
import qualified AST.Selectors as Selectors
import qualified AST.Prim.Name as N
import qualified Data.Index as Index
import qualified Elm.ModuleName as ModuleName
import qualified AST.Prim.Module as Module
import qualified Reporting.Annotation as A
import qualified Type.Readout as R

import Firmiana.JsElab.Base (Env(..), M, request, fresh, unresolved, refuse, counted, varExpr, basics, dummy, firstArg, fromChars)
import Firmiana.JsElab.Types (typeText, isVectorT, isVectorHome, sortKey, basicsMembers, isContainer, isCustomOrVar, superBindings, hasSuper, superOk, validFor)
import Firmiana.JsElab.Facts (EqF(..))
import Firmiana.JsElab.Members (determined, eqFn, compareFn, dictMember, customMember, hiddenArg, memberAt)
import Firmiana.JsElab.Literals (unresolvedAt)



-- HEADS


-- | what a use of a name becomes
data Head
  = Keep                                       -- ^ itself
  | Prefix Can.Expr [Can.Expr]                 -- ^ another function, called with these arguments first
  | Builder Int ([Can.Expr] -> Can.Expr)       -- ^ an expression of exactly this many arguments


applyHead :: A.Region -> Can.Expr -> Head -> [Can.Expr] -> M Can.Expr
applyHead region func h args =
  let at = A.At region in
  case h of
    Keep ->
      return (if null args then func else at (Can.Call func args))

    Prefix g hidden ->
      return (if null (hidden ++ args) then g else at (Can.Call g (hidden ++ args)))

    Builder n build
      | length args >= n ->
          let (now, rest) = splitAt n args in
          return (if null rest then build now else at (Can.Call (build now) rest))
      | otherwise ->
          do  names <- mapM (const fresh) [length args + 1 .. n]
              let params = map (\x -> at (Can.PVar x)) names
              return (at (Can.Lambda params (build (args ++ map (\x -> at (Can.VarLocal x)) names))))



-- CLASSIFY A USE


-- | a use of `home.name` whose scheme (its full type) is `scheme` (`constrained`: the written `$where` scheme, if the
-- name has one) at the recorded instance `inst`
classify :: Env -> A.Region -> ModuleName.Canonical -> N.Name -> R.TType -> Maybe Can.Type -> Maybe R.TType -> M Head
classify env region home name scheme written inst =
  case (written >>= Constraints.unwrap, inst) of
    -- (JS-d3, rule 5) a selector (A5b): the member of its subject's type at this use
    (_, _) | Selectors.isAttachedHome home ->
      case (written >>= Selectors.parts . Can.Forall Map.empty, inst) of
        (Just p, Just i) | Right s <- R.matchT (R.canToTType (Selectors._type p)) i, Just subject <- Map.lookup (Selectors._subject p) s ->
          do  m <- memberAt env (N.toChars (Selectors._member p)) subject
              case m of
                Just e -> counted >> return (Prefix e [])
                Nothing ->
                  do  request (N.toChars (Selectors._member p)) subject (Just i)
                      refuse ("the attached function `" ++ N.toChars name ++ "` by its bare name (its member is not known at the type here)")
                      return Keep
        _ ->
          do  refuse ("the attached function `" ++ N.toChars name ++ "` by its bare name (no recorded type)")
              return Keep

    -- (JS-c2) `Vector.sort` and `Vector.sortBy` of the overlay at an element (key) type Elm's `compare` does not order as C does
    (_, Just i) | isVectorHome env home, N.toChars name `elem` ["sort", "sortBy"], Just t <- sortKey i, not (validFor "compare" t) ->
      sortVia t

    -- (JS-d3, rule 5) an inferred scheme (A5a) is called as a written one: its definition got the hidden parameters
    -- (elabTop), or it keeps its marker and the program is refused

    (Just (real, required), Just i) ->
      do  let subst = fmap (determined env required) (either (const Nothing) Just (R.matchT (R.canToTType real) i))
          hidden <- mapM (hiddenArg env subst) required
          let display = Module.toChars (ModuleName._module home) ++ "." ++ Members.displayName name
          case sequence hidden of
            Just hs | Just s <- subst, all (uncurry superOk) (superBindings (R.canToTType real) s) ->
              do  counted
                  return (Prefix (A.At region (varExpr env region home name)) hs)
            Just _ | Just _ <- subst ->
              do  refuse (display ++ " (a `number`, `comparable` or `appendable` type variable of it at a custom type: JavaScript"
                          ++ " computes its operators and literals with Elm's kernels, slice JS-e)")
                  return Keep
            -- (ITER-de) `where` lines over `toIter`/`fromIter`: JavaScript does not attach those members yet
            _ | any (\(Constraints.Required m _ _) -> N.toChars m `elem` ["toIter", "fromIter"]) required ->
              do  refuse (display ++ " (its `where` lines need `toIter` or `fromIter`, which JavaScript does not attach yet)")
                  return Keep
            _ ->
              do  refuse (display ++ " (the attached functions it needs are not known at the types of this use: if the program"
                          ++ " compiles to C, please report it as a compiler bug)")
                  return Keep

    (Just _, Nothing) ->
      do  refuse (Module.toChars (ModuleName._module home) ++ "." ++ Members.displayName name ++ " (no recorded type)")
          return Keep

    -- (JS-d3, scope 5) `==` and `/=`: the member of a type with its own `eq`, a comparison of the containers that calls it
    (Nothing, _) | home == ModuleName.basics, N.toChars name `elem` ["eq", "neq"] ->
      eqHead env region (N.toChars name) inst

    (Nothing, _) | home == ModuleName.basics, Just member <- lookup (N.toChars name) basicsMembers ->
      case inst >>= firstArg of
        Just t | not (validFor member t) -> opHead env region (home, name) member t
        _ -> return Keep

    (Nothing, _) | hasSuper scheme ->
      case inst >>= \i -> either (const Nothing) Just (R.matchT scheme i) of
        Just s | all (uncurry superOk) (superBindings scheme s) -> return Keep
        -- (JS-d3, scope 2) `List.sort` and `List.sortBy` at a type with `compare` (or a list or tuple of one) are
        -- `List.sortWith` with the member
        Just s | home == ModuleName.list, N.toChars name `elem` ["sort", "sortBy"], (R.KComparable, t) : more <- superBindings scheme s
               , all (R.eqT t . snd) more ->
          sortVia t
        Just s | (_, t) : _ <- filter (not . uncurry superOk) (superBindings scheme s) -> superRefusal t
        _ -> unresolved >> return Keep

    _ -> return Keep
  where
    superRefusal t =
      do  refuse (Module.toChars (ModuleName._module home) ++ "." ++ Members.displayName name ++ " (a `number`, `comparable` or"
                  ++ " `appendable` type variable of it at " ++ typeText t ++ ": JavaScript computes it with Elm's kernels, slice JS-e)")
          return Keep

    -- `sort` and `sortBy` (of List, or of the overlay's Vector, JS-c2) at the element (or key) type `t`: `sortWith` with `compare` at t
    sortVia t =
      do  c <- compareFn env region t
          case c of
            Just cmp ->
              do  counted
                  a <- fresh
                  b <- fresh
                  let at = A.At region
                      sortWith = at (Can.VarForeign home (fromChars "sortWith") dummy)
                      var x = at (Can.VarLocal x)
                      by f = at (Can.Lambda [at (Can.PVar a), at (Can.PVar b)] (at (Can.Call cmp [at (Can.Call f [var a]), at (Can.Call f [var b])])))
                  return $
                    if N.toChars name == "sort"
                      then Prefix sortWith [cmp]
                      else Builder 2 (\xs -> case xs of { [f, l] -> at (Can.Call sortWith [by f, l]); _ -> at Can.Unit })
            Nothing -> superRefusal t


eqHead :: Env -> A.Region -> String -> Maybe R.TType -> M Head
eqHead env region op inst =
  case inst >>= firstArg of
    Nothing -> return Keep
    Just t ->
      do  r <- eqFn env region t
          case r of
            Structural -> return Keep
            EqFn f ->
              do  counted
                  let at = A.At region
                  if op == "eq"
                    then return (Prefix f [])
                    else return (Builder 2 (\xs -> at (Can.Call (at (basics "not")) [at (Can.Call f xs)])))
            Cannot why ->
              do  refuse (_where env ++ " (" ++ why ++ ", slice JS-e)")
                  return Keep


-- | rule 4: an operator or a `Basics` function whose operand type `t` is not one of Elm's: the member of `t`
opHead :: Env -> A.Region -> (ModuleName.Canonical, N.Name) -> String -> R.TType -> M Head
opHead env region _ member t =
  let
    -- the member at the operand type: a custom type's (rules 1 and 3) or, at a variable of the enclosing definition, its
    -- hidden parameter (JS-d3: `half x y = x / y` without a type annotation, A5a)
    memberHere m =
      case R.strip t of
        t' | m == "compare", isContainer t' || isVectorT env t' -> compareFn env region t'
        t'@(R.TCon th tn _) -> customMember env t' th tn m
        t'@(R.TVar _ _ _) -> dictMember env m t'
        _ -> return Nothing
  in
  case R.strip t of
    t0 | isCustomOrVar t0 || isContainer t0 ->
      case member of
        _ | member `elem` ["lt", "gt", "le", "ge"] ->
           do cmpM <- memberHere "compare"
              case cmpM of
                Just cmp ->
                  do  counted
                      let at = A.At region
                          (op, ctor, index) =
                            case member of
                              "lt" -> ("eq", "LT", Index.first)
                              "gt" -> ("eq", "GT", Index.third)
                              "le" -> ("neq", "GT", Index.third)
                              _    -> ("neq", "LT", Index.first)
                          order = at (Can.VarCtor Can.Enum ModuleName.basics (fromChars ctor) index dummy)
                          test = at (Can.VarForeign ModuleName.basics (fromChars op) dummy)
                      return (Builder 2 (\xs -> at (Can.Call test [at (Can.Call cmp xs), order])))
                Nothing -> unresolvedAt env t >> return Keep

          -- Elm's definitions (Basics.max, min, clamp) with the comparisons through the member `compare`
          | member `elem` ["max", "min", "clamp"] ->
           do cmpM <- memberHere "compare"
              case cmpM of
                Just cmp ->
                  do  counted
                      let arity = if member == "clamp" then 3 else 2
                      names <- replicateM arity fresh
                      let at = A.At region
                          var x = at (Can.VarLocal x)
                          order ctor index = at (Can.VarCtor Can.Enum ModuleName.basics (fromChars ctor) index dummy)
                          is a b ctor index = at (Can.Call (at (basics "eq")) [at (Can.Call cmp [a, b]), order ctor index])
                          body =
                            case (member, map var names) of
                              ("max", [x, y]) -> at (Can.If [(is x y "GT" Index.third, x)] y)
                              ("min", [x, y]) -> at (Can.If [(is x y "LT" Index.first, x)] y)
                              (_, [lo, hi, v]) -> at (Can.If [(is v lo "LT" Index.first, lo), (is v hi "GT" Index.third, hi)] v)
                              _ -> at Can.Unit
                          bind xs = foldr (\(n, x) b -> at (Can.Let (Can.Def (at n) [] x) b)) body (zip names xs)
                      return (Builder arity bind)
                Nothing -> unresolvedAt env t >> return Keep

          | otherwise ->
           do fM <- memberHere member
              case fM of
                Just f -> counted >> return (Prefix f [])
                Nothing -> unresolvedAt env t >> return Keep

    _ -> unresolvedAt env t >> return Keep
