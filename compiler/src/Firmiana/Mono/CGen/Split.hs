{-# OPTIONS_GHC -Wall #-}
module Firmiana.Mono.CGen.Split
  ( Files(..)
  , bodySize
  , split
  )
  where


-- CS-2 (docs/notes/CS-2.md): the C of a large program as N files that are compiled side by side, and a header for all of them.
--
--   * the header has the runtime and the types. A variable of the runtime that can be written is defined in the first file (FMN_PART0)
--     and `extern` in the others, and so is an fmn_code, whose address says which closure it is. The runtime's functions and tables of
--     constants stay `static` in every file, so that the C compiler can inline them, but not its long functions (`longFunction`), which
--     took a quarter of the compile time and made nothing faster: they are in the first file, as is a function that was not static;
--   * the program's functions are divided in their order, evenly by bytes; the closure entry of a function goes where the function goes;
--   * a variable goes to the first file that uses it. What one file alone uses stays `static`, everything else is external and hidden;
--   * a string literal is in every file that uses it (it is never written, and strings are not told apart by their address), and so is a
--     function that the generator marks `inline`;
--   * a file declares what it uses, not everything there is.
--
-- `split` works on the finished text (Firmiana.Mono.CGen.Items), so the generator does not know of it, and the C of `--output=x.c` is what
-- it was. Nothing: the text has something that cannot be divided (a function under `#if`); it is then compiled as one file.


import qualified Data.ByteString.Builder as B
import qualified Data.List as List
import qualified Data.Map.Strict as Map
import qualified Data.Set as Set

import qualified String as S

import Firmiana.Mono.CGen.Items (Item(..), Kind(..), items, shared, usable)
import Firmiana.Mono.CGen.Pieces (CText(..), Piece(..))


data Files =
  Files
    { fiHeader :: B.Builder
    , fiParts :: [B.Builder]
    }


-- | the bytes of the program's own C, without the runtime
bodySize :: CText -> Int
bodySize ctext =
  List.foldl' (\n t -> n + S.size t) 0 (texts (ctBody ctext))


-- | the pieces, with the lines that follow each other as one
texts :: [Piece] -> [S.String]
texts pieces =
  case pieces of
    [] -> []
    Packed text _ : rest -> text : texts rest
    Loose _ : _ ->
      let (ls, rest) = span isLoose pieces in S.fromChars (concatMap line ls) : texts rest
  where
    isLoose p = case p of { Loose _ -> True; Packed _ _ -> False }
    line p = case p of { Loose l -> l ++ "\n"; Packed _ _ -> "" }



-- THE DIVISION


-- | a name of the program: its number is the place of its first item in the text
data Entity =
  Entity
    { enName :: S.String
    , enItems :: [Item]          -- one; a variable that is declared before it gets its value has two
    , enPlaces :: [Int]          -- the numbers of the items
    , enUses :: [Int]
    }


-- | `count` files (at least 2), named after the header's `name`
split :: String -> Int -> Int -> CText -> Maybe Files
split name longFunction count ctext =
  do  top <- items (S.fromChars (ctHead ctext))
      body0 <- mapM items (texts (ctBody ctext))
      (types, rest) <- conditionals (concat body0) [] []
      return (divide name longFunction count top types rest)


-- | the lines under a `#if` of the generated part, which must hold no function and no variable, and the types; and the other items
conditionals :: [Item] -> [Item] -> [Item] -> Maybe ([Item], [Item])
conditionals list types rest =
  case list of
    [] -> Just (reverse types, reverse rest)
    it : more
      | itKind it == Raw && S.startsWith sIf (itText it) -> inside (1 :: Int) more (it : types)
      | itKind it == Declares || itKind it == Raw -> conditionals more (it : types) rest
      | otherwise -> conditionals more types (it : rest)
  where
    inside depth its done =
      case its of
        it : more
          | itKind it == Raw || itKind it == Declares ->
              let depth' = if S.startsWith sIf (itText it) then depth + 1 else if S.startsWith sEndif (itText it) then depth - 1 else depth in
              if depth' == 0 then conditionals more (it : done) rest else inside depth' more (it : done)
        _ -> Nothing


divide :: String -> Int -> Int -> [Item] -> [Item] -> [Item] -> Files
divide name longFunction count top types list =
  Files header (map part [0 .. count - 1])
  where
    functionNames = Set.fromList [ itName it | it <- list, itKind it == Function ]

    -- the program's functions and variables, numbered in the order of the text
    numbered = zip [0 :: Int ..] [ it | it <- list, itKind it /= Prototype ]
    numberOf = Map.fromListWith min [ (itName it, i) | (i, it) <- numbered ]
    grouped = Map.fromListWith (flip (++)) [ (Map.findWithDefault i (itName it) numberOf, [(i, it)]) | (i, it) <- numbered ]
    entities = Map.mapWithKey entity grouped
    entity i placed =
      let its = map snd placed in
      Entity (maybe S.empty itName (first its)) its (map fst placed)
             (Set.toList (Set.delete i (Set.fromList [ n | it <- its, u <- Set.toList (itUses it), Just n <- [Map.lookup u numberOf] ])))
    isFunction e = maybe False ((== Function) . itKind) (first (enItems e))

    -- the functions, an entry and a value beside the function of the same number
    functions = [ (i, e) | (i, e) <- Map.toList entities, isFunction e, not (isCopied e) ]
    clones = Map.fromList [ (k, i) | (i, e) <- functions, Just (True, k) <- [cloneOf (enName e)] ]
    rank (i, e) =
      case cloneOf (enName e) of
        Just (_, k) -> (Map.findWithDefault i k clones, i)
        Nothing -> (i, i)
    ordered = List.sortOn rank functions
    sizeOf e = List.foldl' (\n it -> n + S.size (itText it)) 0 (enItems e)
    total = max 1 (List.foldl' (\n (_, e) -> n + sizeOf e) 0 ordered)
    functionPart = Map.fromList (place 0 ordered)
    place done fs =
      case fs of
        [] -> []
        (i, e) : more -> (i, min (count - 1) (done * count `div` total)) : place (done + sizeOf e) more

    -- a variable is where it is used first; what `itUses` cannot name is in the last file
    homes = List.foldl' (\hs (i, e) -> reach (Map.findWithDefault 0 i functionPart) hs (usesOf e)) functionPart ordered
    reach p hs uses =
      List.foldl' (\m u -> if Map.member u m then m else reach p (Map.insert u p m) (maybe [] usesOf (Map.lookup u entities))) hs uses
    homeOf i = Map.findWithDefault (count - 1) i homes

    usesByPart = Map.fromListWith Set.union
      [ (homeOf i, Set.fromList (i : usesOf e)) | (i, e) <- Map.toList entities, not (isCopied e) ]

    -- with what the copied functions among them use: it is used in the same file
    usesOf e = if any (`Set.member` copied) (enUses e) then Set.toList (List.foldl' withCopies Set.empty (enUses e)) else enUses e
    withCopies seen u =
      if Set.member u seen then seen
      else if Set.member u copied then List.foldl' withCopies (Set.insert u seen) (maybe [] enUses (Map.lookup u entities))
      else Set.insert u seen
    copied = Set.fromList [ i | (i, e) <- Map.toList entities, isFunction e, isCopied e ]

    -- names of another form (fmn_init) are not in `itUses`: every file declares them
    unseen = Set.fromList [ i | (i, e) <- Map.toList entities, not (usable (enName e)), not (isCopied e) ]
    external = Set.unions
      [ unseen
      , Set.fromList [ i | (n, i) <- Map.toList numberOf, Set.member n fromRuntime ]
      , Set.fromList [ u | (p, us) <- Map.toList usesByPart, u <- Set.toList us, homeOf u /= p, not (maybe False isCopied (Map.lookup u entities)) ] ]
    -- the runtime declares them, for the generated part to define
    fromRuntime = Set.intersection functionNames (Set.fromList [ itName it | it <- top, itKind it == Prototype ])

    header = mconcat (B.stringUtf8 hidden : map runtimeItem top ++ map (S.toBuilder . itText) types ++ map undefinedPrototype list)
    undefinedPrototype it =
      if itKind it == Prototype && not (Set.member (itName it) functionNames) then S.toBuilder (itText it) else mempty
    runtimeItem it
      | itKind it == Prototype && (Set.member (itName it) fromRuntime || Set.member (itName it) long) = define it
      | itKind it == Function && Set.member (itName it) long = firstFile (define it) (declareFunction True it)
      | otherwise = inHeader it
    -- not a function that is short or inline under another `#if` (fmn_alloc)
    long = Set.difference (Set.fromList (map itName longs)) (Set.fromList (map itName shorts))
    (longs, shorts) = List.partition isLong [ it | it <- top, itKind it == Function ]
    isLong it = itStatic it && not (itInline it) && S.size (itText it) - itHead it > longFunction

    part p =
      let wanted = Set.union unseen (Map.findWithDefault Set.empty p usesByPart)
          mine = [ (i, e) | i <- Set.toAscList wanted, Just e <- [Map.lookup i entities] ]
      in
      mconcat
        ( B.stringUtf8 ((if p == 0 then "#define FMN_PART0 1\n" else "") ++ "#include \"" ++ name ++ "\"\n")
          : [ declareFunction (Set.member i external) it | (i, e) <- mine, it <- enItems e, itKind it == Function ]
          -- in the order of the text: a value may need another variable, which comes between a declaration and this value
          ++ map snd (List.sortOn fst [ (n, variable (isCopied e) (Set.member i external) (homeOf i == p) it) | (i, e) <- mine, (n, it) <- zip (enPlaces e) (enItems e), itKind it == Variable ])
          ++ [ S.toBuilder (itText it) | (_, e) <- mine, isCopied e, it <- enItems e, itKind it == Function ]
          ++ [ function (Set.member i external) it | (i, e) <- Map.findWithDefault [] p functionsByPart, it <- enItems e ] )
    functionsByPart = Map.fromListWith (++) [ (homeOf i, [(i, e)]) | (i, e) <- reverse ordered ]


first :: [a] -> Maybe a
first list =
  case list of
    a : _ -> Just a
    [] -> Nothing


-- | is it in every file that uses it?
isCopied :: Entity -> Bool
isCopied e =
  S.startsWith sLiteral (enName e) || any itInline (enItems e)


-- | the number of the clone in `f12_name`, `entry12`, `val12_name`; is it the function itself?
cloneOf :: S.String -> Maybe (Bool, Int)
cloneOf name
  | S.startsWith sEntry name = after False 5
  | S.startsWith sValue name = after False 3
  | S.startsWith sFunction name = after True 1
  | otherwise = Nothing
  where
    after isF at = if digit (S.byteAt name at) then Just (isF, number 0 at) else Nothing
    number n i = let c = S.byteAt name i in if digit c then number (n * 10 + c - 48) (i + 1) else n
    digit c = c >= 48 && c <= 57



-- THE TEXT


hidden :: String
hidden =
  "/* CS-2: what the files of this program share; hidden: no way over a table of the linker */\n\
  \#if defined(__GNUC__) && (defined(__ELF__) || defined(__APPLE__))\n\
  \#  define FMN_HID __attribute__((visibility(\"hidden\")))\n\
  \#else\n\
  \#  define FMN_HID\n\
  \#endif\n"


-- | an item of the runtime in the header
inHeader :: Item -> B.Builder
inHeader it =
  case itKind it of
    Variable | not (itConst it) -> firstFile (define it) (declareVariable it)
    Function | not (itStatic it) -> firstFile (S.toBuilder (itText it)) (declareFunction False it)
    _ -> S.toBuilder (itText it)


firstFile :: B.Builder -> B.Builder -> B.Builder
firstFile definition declaration =
  B.stringUtf8 "\n#ifdef FMN_PART0\n" <> definition <> B.stringUtf8 "\n#else\n" <> declaration <> B.stringUtf8 "\n#endif\n"


-- | without `static`: external and hidden
define :: Item -> B.Builder
define it =
  S.toBuilder (S.slice (itText it) 0 (itStart it)) <> B.stringUtf8 "FMN_HID " <> S.toBuilder (fst (shared it))


declareVariable :: Item -> B.Builder
declareVariable it =
  B.stringUtf8 "extern FMN_HID " <> foldMap S.toBuilder (snd (shared it))


declareFunction :: Bool -> Item -> B.Builder
declareFunction external it =
  (if external && itStatic it then B.stringUtf8 "FMN_HID " <> S.toBuilder (S.dropBytes 7 text) else S.toBuilder text) <> B.stringUtf8 ";\n"
  where
    text = S.slice (itText it) (itStart it) (itHead it)


function :: Bool -> Item -> B.Builder
function external it =
  if external && itStatic it then define it else S.toBuilder (itText it)


variable :: Bool -> Bool -> Bool -> Item -> B.Builder
variable copied external home it
  | copied || not external = S.toBuilder (itText it)
  | home = define it
  | otherwise = declareVariable it


sIf, sEndif, sLiteral, sEntry, sValue, sFunction :: S.String
sIf = S.fromChars "#if"
sEndif = S.fromChars "#endif"
sLiteral = S.fromChars "fmn_slit"
sEntry = S.fromChars "entry"
sValue = S.fromChars "val"
sFunction = S.fromChars "f"
