{-# OPTIONS_GHC -Wall #-}
-- | JS-d3 (scope 5, decided by the planner): types that define their own `eq` on JavaScript.
--
-- The C output calls the member `T$$eq` wherever `==` is used at `T`, also inside a polymorphic function (`same x y =
-- x == y`, `List.member`), because it specializes every use.  The JavaScript output compiles such a function once, and
-- its `==` is Elm's structural `_Utils_eq`, which does not call the member.  Firmiana.JsElab elaborates `==` at a known type
-- (the member, or a comparison of the containers that calls it); what it cannot elaborate is `==` at a type variable.  So
-- every elaborated module writes facts into its object graph (nodes `$jsEq$..`, which nothing depends on, so the
-- JavaScript output never emits them):
--
--   * `At e f v`: the function `f` (a top level definition, or a let definition `Module.top/g@row:col`) compares the
--     values of its type variable `v` with the structural `==`;
--   * `Flow e f v g w`: `f` passes its variable `v` to the variable `w` of the function `g` (a call, or a function value);
--   * `Reach e g w t`: a use of `g` gives its variable `w` a type that holds the type `t`, which has its own `eq`;
--
-- `e` is the top level definition the fact is in (only facts of definitions the program reaches count).  The check
-- closes `At` over `Flow` and refuses every `Reach` of a variable at which its function compares.  The functions of
-- elm/* packages are known (`List.member` is the one that compares at a variable), so is the overlay's Vector (JS-c2: no kernel
-- compares its elements); a function of any other module
-- without the elaboration stamp (an Elm package, a module built before JS-d3) is taken to compare at every variable.
module Firmiana.JsEqCheck
  ( Fact(..)
  , factName
  , isFact
  , check
  , listMember
  )
  where


import qualified Data.List as List
import qualified Data.Map as Map
import qualified Data.Set as Set

import qualified AST.Members as Members
import qualified AST.Optimized as Opt
import qualified AST.Prim.Name as N
import qualified Elm.ModuleName as ModuleName
import qualified String as S



-- FACTS


data Fact
  = Reach String String String String          -- ^ enclosing definition, function, its variable, the type with `eq`
  | At String String String                    -- ^ enclosing definition, function, its variable
  | Flow String String String String String    -- ^ enclosing definition, function, its variable, callee, its variable
  deriving (Eq, Ord, Show)


prefix :: String
prefix = "$jsEq$"


-- | the name of the node that carries a fact (`k` keeps the names apart)
factName :: Int -> Fact -> N.Name
factName k fact =
  N.fromString (S.fromChars (prefix ++ List.intercalate "\t" (show k : fields)))
  where
    fields =
      case fact of
        Reach e g w t -> ["R", e, g, w, t]
        At e f v -> ["A", e, f, v]
        Flow e f v g w -> ["F", e, f, v, g, w]


isFact :: N.Name -> Bool
isFact name =
  prefix `List.isPrefixOf` N.toChars name


decode :: N.Name -> Maybe Fact
decode name =
  do  rest <- List.stripPrefix prefix (N.toChars name)
      case splitTabs rest of
        [_, "R", e, g, w, t] -> Just (Reach e g w t)
        [_, "A", e, f, v] -> Just (At e f v)
        [_, "F", e, f, v, g, w] -> Just (Flow e f v g w)
        _ -> Nothing


splitTabs :: String -> [String]
splitTabs str =
  case break (== '\t') str of
    (a, _ : rest) -> a : splitTabs rest
    (a, []) -> [a]


enclosing :: Fact -> String
enclosing fact =
  case fact of
    Reach e _ _ _ -> e
    At e _ _ -> e
    Flow e _ _ _ _ -> e



-- KNOWN FUNCTIONS


-- | `elm/core:List.member`, the function of elm/core that compares at its variable `a`
listMember :: String
listMember =
  Members.homeChars ModuleName.list ++ ".member"


-- the functions of elm/* packages that compare at a variable (every other function of elm/* does not)
known :: Set.Set (String, String)
known =
  Set.fromList [ (listMember, "a") ]



-- CHECK


-- | the refusals: all the nodes of the program, its roots (the `main` values), the name of the stamp node
check :: Map.Map Opt.Global Opt.Node -> [Opt.Global] -> N.Name -> [String]
check nodes roots stampName =
  List.nub [ message g w t | Reach _ g w t <- facts, compares g w ]
  where
    reachable = walk Set.empty roots
    walk seen todo =
      case todo of
        [] -> seen
        g : rest
          | Set.member g seen -> walk seen rest
          | otherwise -> walk (Set.insert g seen) (maybe [] (Set.toList . depsOf) (Map.lookup g nodes) ++ rest)

    reachableIds = Set.map idOf reachable
    facts = [ f | Opt.Global _ n <- Map.keys nodes, Just f <- [decode n], Set.member (enclosing f) reachableIds ]

    stamped = Set.fromList [ Members.homeChars h | Opt.Global h n <- Map.keys nodes, n == stampName ]

    eqAt = close (Set.union known (Set.fromList [ (f, v) | At _ f v <- facts ]))
    close s =
      let s' = Set.union s (Set.fromList [ (f, v) | Flow _ f v g w <- facts, Set.member (g, w) s ]) in
      if Set.size s' == Set.size s then s else close s'

    compares g w =
      Set.member (g, w) eqAt || unknownHome g

    -- (JS-c2) the overlay's Vector (its marker constructor is in the graph, as Generate.JavaScript tells it): its kernels never
    -- compare elements with `==` (`==` at a Vector type is elaborated where it is used, Firmiana.JsElab.eqFn)
    overlays = Set.fromList [ Members.homeChars h | Opt.Global h n <- Map.keys nodes, N.toChars n == "FmnVectorBuiltin" ]

    -- a top level function of a module without the stamp that is not one of elm/* (or the overlay's Vector): it may compare anywhere
    unknownHome g =
      not (isLocal g) && not (Set.member (homeOf g) stamped) && not ("elm/" `List.isPrefixOf` g) && not (Set.member (homeOf g) overlays)

    message g w t =
      t ++ " has its own `eq`, but on JavaScript " ++ display g ++ " compares the values of its type variable `" ++ w
        ++ "` with Elm's structural `==`, which does not call it"
        ++ (if unknownHome g && not (Set.member (g, w) eqAt) then " (its module was not compiled with the JavaScript elaboration, so I cannot tell)" else "")


idOf :: Opt.Global -> String
idOf (Opt.Global h n) =
  Members.homeChars h ++ "." ++ N.toChars n


isLocal :: String -> Bool
isLocal g =
  '/' `elem` dropWhile (/= ':') g && '@' `elem` g


-- `pkg:Module.Sub` of `pkg:Module.Sub.name`
homeOf :: String -> String
homeOf g =
  reverse (drop 1 (dropWhile (/= '.') (reverse g)))


-- `List.member` of `elm/core:List.member`; `the let definition g in Main.f` of `author/project:Main.f/g@3:5`
display :: String -> String
display g =
  let plain = drop 1 (dropWhile (/= ':') g) in
  if isLocal g
    then
      let (top, rest) = break (== '/') plain in
      "the let definition `" ++ takeWhile (/= '@') (drop 1 rest) ++ "` in " ++ top
    else plain


depsOf :: Opt.Node -> Set.Set Opt.Global
depsOf node =
  case node of
    Opt.Define _ deps -> deps
    Opt.DefineTailFunc _ _ deps -> deps
    Opt.Cycle _ _ _ deps -> deps
    Opt.PortIncoming _ deps -> deps
    Opt.PortOutgoing _ deps -> deps
    Opt.Link g -> Set.singleton g
    Opt.Kernel _ deps -> deps
    _ -> Set.empty
