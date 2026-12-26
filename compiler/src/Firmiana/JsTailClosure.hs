{-# OPTIONS_GHC -Wall #-}
{-# LANGUAGE OverloadedStrings #-}
module Firmiana.JsTailClosure
  ( closureInLoop
  , scopedLoop
  , scopedTailCall
  )
  where


-- Firmiana (COMPAT-2, #1813 #2268 #2017 #2221): a function made inside a tail call loop captures the values of its own iteration.
--
-- Elm's JavaScript turns a self tail call into `while (true)` that assigns the parameters, and a variable bound in the loop body is
-- a `var` of the whole function. A closure made in one iteration therefore read the values of the last one:
-- `loop (n - 1) ((\() -> n) :: list)` gave [0,0,0], and a continuation that was passed on referred to itself (stack overflow).
-- The C and WebAssembly outputs were right, so JavaScript differs from Elm here on purpose.
--
-- Only a loop that makes such a closure is changed. Its body becomes a function of its own, called once per iteration, so that every
-- iteration has its own variables; a tail call stores the next arguments and returns:
--
--     var $next$n = $param$n;
--     var $loop$again;
--     var $loop$step = function (n) { ... $next$n = n - 1; $loop$again = true; return null; ... };
--     while (true) {
--       $loop$again = false;
--       var $loop$result = $loop$step($next$n);
--       if (!$loop$again) { return $loop$result; }
--     }
--
-- The parameters are copied first: above nine of them they belong to curried closures, which a partial application uses again.


import qualified Data.Map as Map
import qualified Data.Set as Set

import qualified AST.Optimized as Opt
import qualified AST.Prim.Name as N
import qualified Generate.JavaScript.Builder as JS
import qualified Generate.JavaScript.Name as JsName



-- WHICH LOOPS


-- | does the body of the tail loop with the parameters `args` make a function that reads a variable which a later iteration
-- assigns: a parameter that some tail call changes, or a variable bound in the body?
closureInLoop :: [N.Name] -> Opt.Expr -> Bool
closureInLoop args body =
  any (\read_ -> not (Set.disjoint read_ assigned)) (closures body)
  where
    calls = tailCalls body
    changed arg = any (any (\(a, e) -> a == arg && not (isVar arg e))) calls
    assigned = Set.union (Set.fromList (filter changed args)) (bound body)
    isVar name e =
      case e of
        Opt.VarLocal other -> other == name
        _ -> False


-- | for each outermost function made in the loop body: the local names it reads
closures :: Opt.Expr -> [Set.Set N.Name]
closures expr =
  case expr of
    Opt.Function _ body -> [ reads_ body ]
    Opt.Let (Opt.TailDef _ _ loop) body -> reads_ loop : closures body
    _ -> concatMap closures (children expr)


-- | the names bound in the loop body itself (not inside its functions)
bound :: Opt.Expr -> Set.Set N.Name
bound expr =
  case expr of
    Opt.Function _ _ -> Set.empty
    Opt.Let (Opt.TailDef name _ _) body -> Set.insert name (bound body)
    Opt.Let (Opt.Def name value) body -> Set.insert name (Set.union (bound value) (bound body))
    Opt.Destruct (Opt.Destructor name _) body -> Set.insert name (bound body)
    _ -> Set.unions (map bound (children expr))


-- | the argument lists of the tail calls of this loop
tailCalls :: Opt.Expr -> [[(N.Name, Opt.Expr)]]
tailCalls expr =
  case expr of
    Opt.Function _ _ -> []
    Opt.TailCall _ args -> [ args ]
    Opt.Let (Opt.TailDef _ _ _) body -> tailCalls body
    _ -> concatMap tailCalls (children expr)


reads_ :: Opt.Expr -> Set.Set N.Name
reads_ expr =
  case expr of
    Opt.VarLocal name -> Set.singleton name
    Opt.Destruct (Opt.Destructor _ path) body -> Set.insert (root path) (reads_ body)
    Opt.Case _ name _ _ -> Set.insert name (Set.unions (map reads_ (children expr)))
    _ -> Set.unions (map reads_ (children expr))
  where
    root path =
      case path of
        Opt.Index _ p -> root p
        Opt.Field _ p -> root p
        Opt.Unbox p -> root p
        Opt.Root name -> name


children :: Opt.Expr -> [Opt.Expr]
children expr =
  case expr of
    Opt.List es -> es
    Opt.Function _ body -> [ body ]
    Opt.Call f es -> f : es
    Opt.TailCall _ args -> map snd args
    Opt.If branches final -> concat [ [c, e] | (c, e) <- branches ] ++ [ final ]
    Opt.Let (Opt.Def _ value) body -> [ value, body ]
    Opt.Let (Opt.TailDef _ _ loop) body -> [ loop, body ]
    Opt.Destruct _ body -> [ body ]
    Opt.Case _ _ decider jumps -> inline decider ++ map snd jumps
    Opt.Access record _ -> [ record ]
    Opt.Update record fields -> record : Map.elems fields
    Opt.Record fields -> Map.elems fields
    Opt.Pair a b -> [ a, b ]
    Opt.Triple a b c -> [ a, b, c ]
    _ -> []
  where
    inline decider =
      case decider of
        Opt.Leaf (Opt.Inline e) -> [ e ]
        Opt.Leaf (Opt.Jump _) -> []
        Opt.Chain _ yes no -> inline yes ++ inline no
        Opt.FanOut _ tests fallback -> concatMap (inline . snd) tests ++ inline fallback



-- THE CHANGED LOOP


-- | the statements of the function (its parameters are `JsName.makeParam` of `args`); `clear`: the parameters are set to null once
-- copied (Mode.tailLocals); `body`: the loop body, whose tail calls are `scopedTailCall`
scopedLoop :: Bool -> [N.Name] -> [JS.Stmt] -> [JS.Stmt]
scopedLoop clear args body =
  concatMap copy args
  ++ [ JS.Var again (JS.Bool False)
     , JS.Var step (JS.Function Nothing (map JsName.fromLocal args) body)
     , JS.While (JS.Bool True) $ JS.Block
         [ JS.ExprStmt $ JS.Assign (JS.LRef again) (JS.Bool False)
         , JS.Var result (JS.Call (JS.Ref step) (map (JS.Ref . JsName.makeNext) args))
         , JS.IfStmt (JS.Prefix JS.PrefixNot (JS.Ref again)) (JS.Return (JS.Ref result)) JS.EmptyStmt
         ]
     ]
  where
    copy arg =
      JS.Var (JsName.makeNext arg) (JS.Ref (JsName.makeParam arg))
      : [ JS.ExprStmt $ JS.Assign (JS.LRef (JsName.makeParam arg)) JS.Null | clear ]


-- | a tail call inside `scopedLoop`. The new arguments read the variables of the step function, never the `$next$` ones, so they
-- can be assigned one by one.
scopedTailCall :: [(N.Name, JS.Expr)] -> [JS.Stmt]
scopedTailCall args =
  [ JS.ExprStmt $ JS.Assign (JS.LRef (JsName.makeNext name)) value | (name, value) <- args ]
  ++ [ JS.ExprStmt $ JS.Assign (JS.LRef again) (JS.Bool True), JS.Return JS.Null ]


again, step, result :: JsName.Name
again = JsName.makeLoop "again"
step = JsName.makeLoop "step"
result = JsName.makeLoop "result"
