{-# OPTIONS_GHC -Wall #-}
module Firmiana.Mono.Ir
  ( CloneId(..)
  , MLit(..)
  , MExpr(..)
  , MNode(..)
  , MPat(..)
  , MPatNode(..)
  , DefKind(..)
  , Own(..)
  , paramOwns
  , MDef(..)
  , MProgram(..)
  , UnionShape(..)
  , UniqueClaim(..)
  , RangeClaim(..)
  , StrideClaim(..)
  , SlotClosures(..)
  , noSlots
  , StrideTerm(..)
  , StrideTest(..)
  , BoundAtom(..)
  , BoundSym(..)
  , BoundVec(..)
  , BoundTest(..)
  , children
  , exprRefs
  )
  where


-- Firmiana, stage (iii): the monomorphic typed IR (docs/STAGE3-PLAN.md, section 1).
--
-- The output of the specializer and the input of `Lower`. Every node carries a representation class;
-- no node has a type variable. Calls name a clone (`MGlobal`), not a definition. Slice 0 only defines the
-- types and prints the clone table; slice 1 builds bodies.


import qualified Data.Map.Strict as Map
import qualified Data.Set as Set

import Firmiana.Mono.Class


newtype CloneId = CloneId Int
  deriving (Eq, Ord, Show)


data MLit
  = LInt Integer
  | LFloat Double
  | LChar Int                  -- code point
  | LString String
  | LUnit
  deriving (Eq, Show)


data MExpr = MExpr { mRep :: Class, mNode :: MNode }
  deriving (Show)


data MNode
  = MLit MLit
  | MLocal String                          -- parameter, let or pattern variable
  | MGlobal CloneId                        -- a top level clone: function or value
  | MKernel String Key                     -- a runtime (kernel) function at a key
  | MCtor String Int Key                   -- constructor name, tag, key of the type's parameters
  | MCall MExpr [MExpr]
  | MLam [(String, Class)] MExpr
  | MIf [(MExpr, MExpr)] MExpr
  | MLetVal String MExpr MExpr             -- let name = value in body (a local value; local functions are lifted clones)
  | MSeq MExpr MExpr                       -- evaluate the first for its effect, then the second
  | MCase MExpr [(MPat, MExpr)]
  | MAccess MExpr String Int               -- record, field name, position of the field (fields are in alphabetical order)
  | MUpdate MExpr [(String, MExpr)]
  | MRecord [(String, MExpr)]
  | MTuple [MExpr]
  | MList [MExpr]
  -- added by the Rc pass (Firmiana.Mono.Rc, STAGE4-PLAN section 3); the specializer never makes them
  | MDup [(String, Class)] MExpr           -- add a count to each variable (a struct: to each reference component), then the expression
  | MDrop [(String, Class)] MExpr          -- remove a count from each variable, then the expression
  | MUnpack String Class [(String, Class, [Int])] MExpr
      -- a struct variable that dies here is taken apart: each listed (pattern) variable takes over the counts on the given reference
      -- leaves (indices into the reference leaves of the struct, in order); the counts on all other leaves are dropped (S3, per component)
  | MSpec String [Class] [(String, Class, Int)] (Maybe String) MExpr
      -- S4 drop specialization, always the whole body of a case branch: the scrutinee variable (owned, dies here) is a heap object whose fields
      -- have these classes; each listed pattern variable (with the index of its field) takes over the count of that field. When the object is
      -- unique the other reference fields are dropped and the cell becomes the reuse token of the given name (it is freed at once when there
      -- is no token); when it is shared every listed variable gets a count of its own and the object loses one
  | MReuse String [Int] MExpr              -- S4: the expression is a constructor application (or a cons): it is built in the cell of the token
                                           -- (REUSE-2 2f: or a call of a clone with a token parameter, `mdToken`, which gets the token)
                                           -- (a fresh cell when the token is empty); consumes the token. The list (REUSE-2 2c, Firmiana.Mono.Keep):
                                           -- the fields that the token's cell holds already, and -1 when it has the same constructor
  | MFreeTok String MExpr                  -- S4: the token is not used on this path: free its cell, then the expression
  | MOwn MExpr                             -- the expression is a borrowed value (a view into something that stays alive): add a count, the result is owned
  deriving (Show)


data MPat = MPat { mpRep :: Class, mpNode :: MPatNode }
  deriving (Show)


data MPatNode
  = PWild
  | PVar String
  | PLit MLit
  | PCtor String Int [MPat]                -- name, tag, arguments
  | PRecord [(Int, String, Class)]         -- position, name and class of each field bound
  | PTuple [MPat]
  | PCons MPat MPat
  | PNil
  | PAlias MPat String
  deriving (Show)


data DefKind = Value | Function
  deriving (Eq, Show)


-- | how a function treats a parameter of a reference class (STAGE4-PLAN section 4): it consumes a count (owned), or only looks at the
-- value, which the caller keeps alive for the whole call (borrowed)
data Own = Owned | Borrowed
  deriving (Eq, Show)


-- | the ownership of every parameter of a clone (all owned when the inference has not run)
paramOwns :: MDef -> [Own]
paramOwns d = take (length (mdParams d)) (mdOwn d ++ repeat Owned)


-- | one clone of a definition at a key
data MDef =
  MDef
    { mdClone :: CloneId
    , mdName :: String                     -- id of the definition
    , mdKey :: Key
    , mdKind :: DefKind
    , mdParams :: [(String, Class)]
    , mdResult :: Class
    , mdBody :: Maybe MExpr                -- Nothing while a clone is only listed (slice 0)
    , mdInit :: Maybe Int                  -- position in the module's initialisation order (top level)
    , mdNeeds :: [CloneId]                 -- clones of values that must be initialised first
    , mdLifted :: Maybe CloneId            -- the clone a local function or lambda was lifted out of (its owner)
    , mdVars :: [Int]                      -- the scheme variable index of each part of the key (own variables only:
                                           -- the variables of an enclosing definition belong to the owner's key)
    , mdOwn :: [Own]                       -- ownership of each parameter (S3, Firmiana.Mono.Borrow); empty: all owned (the specializer's output)
    , mdTwin :: Maybe CloneId              -- S7 part 3 (Firmiana.Mono.Twin): the copy of this lifted clone that OWNS its captured variables; the
                                           -- closure object enters it when the call consumes a closure that nobody else holds
    , mdCapsOwned :: Bool                  -- this clone is such a copy: its captured variables are owned (they are borrowed in every other clone)
    , mdToken :: Maybe (String, Int)       -- REUSE-2 2f (Firmiana.Mono.Rc.TokenCall): the token parameter of a copy, and the size class of its cell.
                                           -- Every call of the copy is the expression of an `MReuse`, whose token it gets
    , mdResType :: Maybe (String, [Class]) -- CLO-RET 2 (Firmiana.Mono.UnboxClosure): the result's type when it is a custom type: its id and the
                                           -- classes of its arguments; Nothing: another type, or not known
    }
  deriving (Show)


-- | a custom type as the generated `==` and `compare` need it: whether every constructor is nullary, and the
-- constructors (name, tag, field types). A type parameter inside a field type is `TyCon "#<i>" []` (the i-th
-- parameter); the generator substitutes the arguments of the exact type.
data UnionShape =
  UnionShape
    { usEnum :: Bool
    , usCtors :: [(String, Int, [MType])]
    , usErased :: Maybe MType               -- ERASE-1: the field of a type that is held as its field (Firmiana.Mono.Erase)
    }
  deriving (Show)


data MProgram =
  MProgram
    { mpClones :: [MDef]                   -- in initialisation order, main last
    , mpMain :: Maybe CloneId
    , mpUnions :: Map.Map String UnionShape  -- every custom type of every module, by `Module.Type`
    , mpMembers :: Map.Map (String, MType) CloneId  -- (A3b) the member clones the structural `==`/`compare` helpers call
                                                    -- (Firmiana.Mono.ContainerMembers); roots of the program like main
    , mpDerived :: Set.Set (String, MType)          -- (A4b) the exact types whose `compare` or `hash` is derived: the C
                                                    -- helpers compare and hash them structurally
    , mpOwnMembers :: Set.Set (String, String)      -- (A4b) the (member, type id) of the types with a written `eq`, `compare`
                                                    -- or `hash`: the C generator refuses to reach one without its clone
    , mpUnique :: Map.Map CloneId UniqueClaim       -- HOIST-1 (Firmiana.Mono.Hoist): the vectors a clone knows to be unique;
                                                    -- verified by Firmiana.Mono.HoistCheck, used by the C generator
    , mpGuards :: Map.Map CloneId RangeClaim        -- RANGE-3 (Firmiana.Mono.RangeGuard): the loops over a range that get a second loop
                                                    -- without bounds tests; verified by Firmiana.Mono.RangeGuardCheck
    , mpStrides :: Map.Map CloneId StrideClaim      -- PT-1 (Firmiana.Mono.StrideGuard): the plain tail loops that get one; verified by
                                                    -- Firmiana.Mono.StrideGuardCheck
    , mpSlots :: SlotClosures                       -- CLO-RET 2 (Firmiana.Mono.UnboxClosure): the closures with an entry that returns slots;
                                                    -- verified by Firmiana.Mono.UnboxClosureCheck, used by Twin and the C generator
    }
  deriving (Show)


-- | CLO-RET 2 (docs/notes/CLO-RET.md): the closures whose result, a custom type, is also returned as slots (rule 2's flat struct in the
-- one layout of its type). A type is named by a number here. `scUnflat`: the clones that take a cell of the type apart into slots; a call
-- of one with the call of a function value as its argument is a slots call: the generator enters the closure's typed entry, when it has
-- one, and `unflat` is only for the others (in a worker of version C, Firmiana.Mono.UnboxVersionC, the result may also be `unflat` of a cell). `scBox`: the clones that build the cell from the slots (the entry that returns a word).
data SlotClosures =
  SlotClosures
    { scTypes :: Map.Map Int (String, [Class])      -- the types: the id, and the classes of the arguments
    , scWorkers :: Map.Map CloneId (CloneId, Int)   -- a clone used as a closure value: its worker, and the type
    , scUnflat :: Map.Map CloneId Int
    , scBox :: Map.Map Int CloneId
    , scFlat :: Set.Set Class                       -- version C: the slots structs of its workers (CGen.ClosureSlots.returned)
    }
  deriving (Eq, Show)


noSlots :: SlotClosures
noSlots = SlotClosures Map.empty Map.empty Map.empty Map.empty Set.empty


-- | HOIST-1 (S6 elisions i and ii): what a clone knows about the uniqueness of its vectors. The locals in `ucNames` hold a vector whose
-- count is 1 wherever the clone updates it, so the update needs no test of the count (`KnownUnique`). Their roots: a parameter tested
-- once at entry (`ucEntry`), a parameter every caller passes unique (`ucAssumed`: a unique clone, called only from where the argument
-- is known unique), or a fresh vector made in the body. A loop's test at entry either copies a shared vector (the default, as the
-- rev 556 decision says; the loop's own body is then the unique one) or, with FIRMIANA_HOIST_DISPATCH=1, DISPATCHES (`ucDispatch`: unique
-- vectors go on in the unique clone of the loop; a shared one in the clone's own body, unchanged).
data UniqueClaim =
  UniqueClaim
    { ucEntry :: [Int]                 -- positions of the parameters tested at entry (a self tail loop of its own)
    , ucAssumed :: [Int]               -- positions of the parameters every caller passes unique
    , ucNames :: Set.Set String        -- the locals known unique (the roots and what is derived from them by updates)
    , ucResult :: Bool                 -- the result is a unique vector (every exit is one of `ucNames`, an update of one, or fresh)
    , ucDispatch :: Maybe CloneId      -- the unique clone a loop goes over to when its `ucEntry` vectors are unique
    }
  deriving (Eq, Show)


-- | RANGE-3: what is claimed of a self tail loop over a counted range, so that its bounds tests are made once, before it
-- (docs/RANGE-CHECKS-DESIGN.md; the proof obligations are in Firmiana.Mono.RangeGuardCheck). A vector is named by the position of the
-- parameter that holds it at the head of the loop.
data RangeClaim =
  RangeClaim
    { rgState :: Int                        -- position of the parameter with the state ( elements left, element, whole )
    , rgCount :: String                     -- the pattern variables of the state
    , rgElem :: String
    , rgWhole :: String
    , rgType :: String                      -- the type of the elements: "Int" or the name of a sized integer type
    , rgStep :: Integer
    , rgStepParam :: Maybe Int              -- the step comes in this parameter (the test before the loop compares it with rgStep)
    , rgElems :: Set.Set String             -- locals that are the element
    , rgIndex :: Map.Map String Integer     -- Int locals that are the element plus this offset
    , rgVecs :: Map.Map String Int          -- locals whose length is that of this parameter at the entry of the loop
    , rgRoots :: Map.Map Int (Integer, Integer)   -- the vectors whose tests go, with the least and the greatest offset tested
    }
  deriving (Eq, Show)


-- | PT-1: what is claimed of a self tail loop with a counter among its parameters (docs/notes/PT-1.md; the proof obligations are in
-- Firmiana.Mono.StrideGuardCheck). Parameters are named by position; their values are those at the entry of the loop.
data StrideClaim =
  StrideClaim
    { sgCounter :: Int                      -- the parameter x
    , sgUp :: Bool                          -- the loop ends at x >= end and x grows; else at x < end and x falls
    , sgEnd :: StrideTerm
    , sgStep :: StrideTerm                  -- what x gains (or loses) in a turn, above 0
    , sgTests :: [StrideTest]               -- the bounds tests that F does not make
    , sgCopies :: [(CloneId, CloneId)]      -- the copies without tests of helper functions that F calls: (the copy, its origin)
    , sgFollowers :: [Int]                  -- VEC-LOOP R2: the followers that are the base of a test (entry: 0 <= f <= x)
    , sgCreepers :: [Int]                   -- VEC-LOOP R3: the counters by 0 or 1 that are the index of a test (entry: g + (end - x) <= length)
    , sgBounds :: [BoundTest]               -- GG-1 (Firmiana.Mono.QueryBound): tests whose index lies in [0, sup] in every turn (entry: sup < length)
    , sgFacts :: [BoundAtom]                -- GG-1: the unchanged values that those bounds and the unsigned divisions stand on (entry: 0 <= a <= 2^56)
    , sgRanges :: Bool                      -- GG-1: F was made with the ranges (bound tests and unsigned divisions); else as VEC-LOOP
    }
  deriving (Eq, Show)


-- | GG-1: a value that is the same in every turn of a loop: an Int parameter passed on as it is, or an Int field of a struct parameter
-- passed on as it is (parameter, field position)
data BoundAtom
  = BoundParam Int
  | BoundField Int Int
  deriving (Eq, Ord, Show)


-- | GG-1: an Int expression of such values, computed once at the entry of the loop; every part of it is far inside Int (QueryBound)
data BoundSym
  = SymLit Integer
  | SymAtom BoundAtom
  | SymAdd BoundSym BoundSym
  | SymSub BoundSym BoundSym
  | SymMul Integer BoundSym
  | SymQuot BoundSym Integer                 -- Int `//` by a literal above 0 (truncates, as the program's)
  | SymShr BoundSym Integer                  -- Bitwise64.shiftRightBy a literal in 0..63
  deriving (Eq, Show)


-- | GG-1: the vector of a bound test: a reference parameter of the same length in every turn, or a field of a struct parameter passed on
data BoundVec
  = BVecParam Int
  | BVecField Int Int
  deriving (Eq, Show)


-- | GG-1: a bounds test whose index is >= 0 in every turn and at most `btSup`, the sup at the entry
data BoundTest = BoundTest { btSup :: BoundSym, btVec :: BoundVec }
  deriving (Eq, Show)


data StrideTerm
  = StrideLit Integer
  | StrideParam Int
  deriving (Eq, Show)


-- | a tested index, ((scale * x + offsets + const) >> shift), and the parameter whose length it is tested against (x: siBase)
data StrideTest =
  StrideTest
    { siScale :: Integer
    , siOffsets :: [(Int, Integer)]         -- parameters that do not change in the loop, each times a literal, by position
    , siConst :: Integer
    , siShift :: Integer
    , siVec :: Int
    , siBase :: Int                         -- VEC-LOOP: the parameter in place of x (x itself, a follower or a counter by 0 or 1)
    }
  deriving (Eq, Show)


-- | the direct sub-expressions of a node, in evaluation order
children :: MExpr -> [MExpr]
children (MExpr _ node) =
  case node of
    MLit _ -> []
    MLocal _ -> []
    MGlobal _ -> []
    MKernel _ _ -> []
    MCtor _ _ _ -> []
    MCall f args -> f : args
    MLam _ b -> [b]
    MIf bs e -> concat [ [c, b] | (c, b) <- bs ] ++ [e]
    MLetVal _ v b -> [v, b]
    MSeq a b -> [a, b]
    MCase s bs -> s : map snd bs
    MAccess x _ _ -> [x]
    MUpdate x fs -> x : map snd fs
    MRecord fs -> map snd fs
    MTuple xs -> xs
    MList xs -> xs
    MDup _ e -> [e]
    MDrop _ e -> [e]
    MOwn e -> [e]
    MUnpack _ _ _ e -> [e]
    MSpec _ _ _ _ e -> [e]
    MReuse _ _ e -> [e]
    MFreeTok _ e -> [e]


-- | the clones an expression refers to, in order of first occurrence
exprRefs :: MExpr -> [CloneId]
exprRefs e0 = go e0 []
  where
    -- T5-E2: one list built from the right, not a list of lists joined (the same list)
    go e acc =
      case mNode e of
        MGlobal c -> c : acc
        _ -> foldr go acc (children e)
