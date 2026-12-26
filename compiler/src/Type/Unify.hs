{-# LANGUAGE OverloadedStrings, PatternGuards #-}
module Type.Unify
  ( Answer(..)
  , unify
  , Policy(..)
  , noPolicy
  , unifyWith
  , comparableContainerIds
  )
  where


import qualified Data.Map.Strict as Map

import qualified AST.Members as Members
import qualified AST.Prim.Name as N
import qualified AST.Prim.TypeName as T
import qualified AST.Prim.TypeVar as T
import qualified Elm.ModuleName as ModuleName
import qualified Type.Error as Error
import qualified Type.Occurs as Occurs
import qualified Type.Slice as Slice
import Type.Type as Type
import qualified Type.UnionFind as UF



-- UNIFY


data Answer
  = Ok [Variable]
  | Err [Variable] Error.Type Error.Type
  | Runaway Bool
      -- ^ unification did not terminate within the step budget, or met a row that
      -- can only be satisfied by an infinite type; True means "infinite type"


-- How many steps one call of `unify` may take. Every step unifies two variables
-- that are not yet equal, so a call that stays within the size of the types being
-- compared needs far fewer. No program that Elm 0.19 accepts comes anywhere near it.
stepBudget :: Int
stepBudget =
  2000000


-- Firmiana (ATTACH A3): a custom type may take the place of one of Elm's `number`, `comparable` and `appendable`
-- variables when it has the members that the variable stands for (Type.Members builds the policy from the member
-- table).  `noPolicy` is Elm's rule: no custom type does.
--
-- (A4b) `_customOk` answers with the positions of the type's arguments that must be comparable too (a derived `compare` of
-- `Tree a` needs `a` to have `compare`), Nothing when the type may not.  `_containerOk` says whether the built-in
-- containers (records, `Maybe`, `Result`, `Array`, `Vector`, `Dict`, `Set`) may take the place of `comparable` (when
-- their parts can): docs/attach/A4B-NOTES.md.
data Policy =
  Policy
    { _customOk :: SuperType -> ModuleName.Canonical -> T.Name -> Check (Maybe [Int])
    , _containerOk :: SuperType -> Check Bool
    }


noPolicy :: Policy
noPolicy =
  Policy (\_ _ _ -> return Nothing) (\_ -> return False)


unify :: Variable -> Variable -> Check Answer
unify =
  unifyWith noPolicy


unifyWith :: Policy -> Variable -> Variable -> Check Answer
unifyWith policy v1 v2 =
  do  answer <-
        case guardedUnify v1 v2 of
          Unify k ->
            Slice.finish $
              k (Vars 0 [] policy) onSuccess $ \(Vars _ vars _) () ->
                do  t1 <- Type.toErrorType v1
                    t2 <- Type.toErrorType v2
                    UF.union v1 v2 errorDescriptor
                    return (Slice.Done (Err vars t1 t2))
      case answer of
        Runaway _ ->
          do  -- what was built so far is abandoned: both sides become Error, as for a mismatch
              UF.union v1 v2 errorDescriptor
              return answer

        _ ->
          return answer


-- the variables created so far (they have to be introduced into the pools afterwards)
-- and the number of steps taken
data Vars =
  Vars !Int [Variable] Policy


onSuccess :: Vars -> () -> Check (Slice.Step Answer)
onSuccess (Vars _ vars _) () =
  return (Slice.Done (Ok vars))


{-# NOINLINE errorDescriptor #-}
errorDescriptor :: Descriptor
errorDescriptor =
  Descriptor Error noRank noMark Nothing



-- CPS UNIFIER


-- Firmiana (T5-SO): a continuation's result is a Slice.Step (an Answer, or the rest of the work)
-- Firmiana (T5-A4): the result is always an Answer (it was `forall r. ... IO r`, and a runaway an exception): a continuation
-- is only ever called last, so `abortRunaway` ends the whole call by not calling any
newtype Unify a =
  Unify (
    Vars
    -> (Vars -> a -> Check (Slice.Step Answer))
    -> (Vars -> () -> Check (Slice.Step Answer))
    -> Check (Slice.Step Answer)
  )


instance Functor Unify where
  fmap func (Unify kv) =
    Unify $ \vars ok err ->
      let
        ok1 vars1 value =
          ok vars1 (func value)
      in
      kv vars ok1 err


instance Applicative Unify where
  pure a =
    Unify $ \vars ok _ ->
      ok vars a

  (<*>) (Unify kf) (Unify kv) =
    Unify $ \vars ok err ->
      let
        ok1 vars1 func =
          let
            ok2 vars2 value =
              ok vars2 (func value)
          in
          kv vars1 ok2 err
      in
      kf vars ok1 err

  (*>) (Unify ka) (Unify kb) =
    Unify $ \vars ok err ->
      let
        ok1 vars1 _ = kb vars1 ok err
      in
      ka vars ok1 err


instance Monad Unify where
  (>>=) (Unify ka) callback =
    Unify $ \vars ok err ->
      let
        ok1 vars1 a =
          case callback a of
            Unify kb -> kb vars1 ok err
      in
      ka vars ok1 err


register :: Check Variable -> Unify Variable
register mkVar =
  Unify $ \vars ok _ ->
    do  var <- mkVar
        ok (case vars of Vars n vs p -> Vars n (var:vs) p) var


customOk :: SuperType -> ModuleName.Canonical -> T.Name -> Unify (Maybe [Int])
customOk super home name =
  Unify $ \vars@(Vars _ _ (Policy ok' _)) ok _ ->
    ok vars =<< ok' super home name


containerOk :: SuperType -> Unify Bool
containerOk super =
  Unify $ \vars@(Vars _ _ (Policy _ ok')) ok _ ->
    ok vars =<< ok' super


mismatch :: Unify a
mismatch =
  Unify $ \vars _ err ->
    err vars ()



-- UNIFICATION HELPERS


data Context =
  Context
    { _first :: Variable
    , _firstDesc :: Descriptor
    , _second :: Variable
    , _secondDesc :: Descriptor
    }


reorient :: Context -> Context
reorient (Context var1 desc1 var2 desc2) =
  Context var2 desc2 var1 desc1



-- MERGE


merge :: Context -> Content -> Unify ()
merge (Context var1 (Descriptor _ rank1 _ _) var2 (Descriptor _ rank2 _ _)) content =
  Unify $ \vars ok _ ->
    ok vars =<<
      UF.union var1 var2 (Descriptor content (min rank1 rank2) noMark Nothing)


fresh :: Context -> Content -> Unify Variable
fresh (Context _ (Descriptor _ rank1 _ _) _ (Descriptor _ rank2 _ _)) content =
  register $ UF.fresh $
    Descriptor content (min rank1 rank2) noMark Nothing



-- ACTUALLY UNIFY THINGS


guardedUnify :: Variable -> Variable -> Unify ()
guardedUnify left right =
  Unify $ \(Vars steps vs policy) ok err ->
    do  equivalent <- UF.equivalent left right
        if equivalent
          then ok (Vars steps vs policy) ()
          else
            if steps >= stepBudget then return (Slice.Done (Runaway False)) else
            let
              step =
                do  let vars = Vars (steps + 1) vs policy
                    leftDesc <- UF.get left
                    rightDesc <- UF.get right
                    case actuallyUnify (Context left leftDesc right rightDesc) of
                      Unify k ->
                        k vars ok err
            in
            if Slice.sliceEnds (steps + 1) then return (Slice.Pause step) else step


subUnify :: Variable -> Variable -> Unify ()
subUnify var1 var2 =
  guardedUnify var1 var2


actuallyUnify :: Context -> Unify ()
actuallyUnify context@(Context _ (Descriptor firstContent _ _ _) _ (Descriptor secondContent _ _ _)) =
  case firstContent of
    FlexVar _ ->
        unifyFlex context firstContent secondContent

    FlexSuper super _ ->
        unifyFlexSuper context super firstContent secondContent

    RigidVar _ ->
        unifyRigid context Nothing firstContent secondContent

    RigidSuper super _ ->
        unifyRigid context (Just super) firstContent secondContent

    Alias home name args realVar ->
        unifyAlias context home name args realVar secondContent

    Structure flatType ->
        unifyStructure context flatType firstContent secondContent

    Error ->
        -- If there was an error, just pretend it is okay. This lets us avoid
        -- "cascading" errors where one problem manifests as multiple message.
        merge context Error



-- UNIFY FLEXIBLE VARIABLES


unifyFlex :: Context -> Content -> Content -> Unify ()
unifyFlex context content otherContent =
  case otherContent of
    Error ->
        merge context Error

    FlexVar maybeName ->
        merge context $
          case maybeName of
            Nothing ->
              content

            Just _ ->
              otherContent

    FlexSuper _ _ ->
        merge context otherContent

    RigidVar _ ->
        merge context otherContent

    RigidSuper _ _ ->
        merge context otherContent

    Alias _ _ _ _ ->
        merge context otherContent

    Structure _ ->
        merge context otherContent



-- UNIFY RIGID VARIABLES


unifyRigid :: Context -> Maybe SuperType -> Content -> Content -> Unify ()
unifyRigid context maybeSuper content otherContent =
  case otherContent of
    FlexVar _ ->
        merge context content

    FlexSuper otherSuper _ ->
        case maybeSuper of
          Just super ->
            if combineRigidSupers super otherSuper then
              merge context content
            else
              mismatch

          Nothing ->
            mismatch

    RigidVar _ ->
        mismatch

    RigidSuper _ _ ->
        mismatch

    Alias _ _ _ realVar ->
        subUnify (_first context) realVar

    Structure _ ->
        mismatch

    Error ->
        merge context Error



-- UNIFY SUPER VARIABLES


unifyFlexSuper :: Context -> SuperType -> Content -> Content -> Unify ()
unifyFlexSuper context super content otherContent =
  case otherContent of
    Structure flatType ->
        unifyFlexSuperStructure context super flatType

    RigidVar _ ->
        mismatch

    RigidSuper otherSuper _ ->
        if combineRigidSupers otherSuper super then
            merge context otherContent
        else
            mismatch

    FlexVar _ ->
        merge context content

    FlexSuper otherSuper _ ->
      case super of
        Number ->
          case otherSuper of
            Number     -> merge context content
            Comparable -> merge context content
            Appendable -> mismatch
            CompAppend -> mismatch

        Comparable ->
          case otherSuper of
            Comparable -> merge context otherContent
            Number     -> merge context otherContent
            Appendable -> merge context (Type.unnamedFlexSuper CompAppend)
            CompAppend -> merge context otherContent

        Appendable ->
          case otherSuper of
            Appendable -> merge context otherContent
            Comparable -> merge context (Type.unnamedFlexSuper CompAppend)
            CompAppend -> merge context otherContent
            Number     -> mismatch

        CompAppend ->
          case otherSuper of
            Comparable -> merge context content
            Appendable -> merge context content
            CompAppend -> merge context content
            Number     -> mismatch

    Alias _ _ _ realVar ->
        subUnify (_first context) realVar

    Error ->
        merge context Error


combineRigidSupers :: SuperType -> SuperType -> Bool
combineRigidSupers rigid flex =
  rigid == flex
  || (rigid == Number && flex == Comparable)
  || (rigid == CompAppend && (flex == Comparable || flex == Appendable))


atomMatchesSuper :: SuperType -> ModuleName.Canonical -> T.Name -> Bool
atomMatchesSuper super home name =
  case super of
    Number ->
      isNumber home name

    Comparable ->
      isNumber home name
      || Error.isString home name
      || Error.isChar home name

    Appendable ->
      Error.isString home name

    CompAppend ->
      Error.isString home name


isNumber :: ModuleName.Canonical -> T.Name -> Bool
isNumber home name =
  home == ModuleName.basics
  &&
  (name == T.int || name == T.float)


unifyFlexSuperStructure :: Context -> SuperType -> FlatType -> Unify ()
unifyFlexSuperStructure context super flatType =
  case flatType of
    App1 home name [] ->
      if atomMatchesSuper super home name then
        merge context (Structure flatType)
      else
        custom home name []

    App1 home name [variable] | home == ModuleName.list && name == T.list ->
      case super of
        Number ->
            mismatch

        Appendable ->
            merge context (Structure flatType)

        Comparable ->
            do  comparableOccursCheck context
                unifyComparableRecursive variable
                merge context (Structure flatType)

        CompAppend ->
            do  comparableOccursCheck context
                unifyComparableRecursive variable
                merge context (Structure flatType)

    App1 home name args | super == Comparable, Just parts <- comparableContainer home name args ->
      -- (A4c, A4b review F4) a `compare` of the type itself wins: a project's own module `Vector` has the id of the core one
      do  own <- customOk super home name
          case own of
            Just _ -> custom home name args
            Nothing -> container parts

    App1 home name args ->
      custom home name args

    Record1 fields ext | super == Comparable ->
      do  more <- closedFields ext
          case more of
            Just others -> container (Map.elems fields ++ others)
            Nothing -> mismatch

    Pair1 a b ->
      case super of
        Number     -> mismatch
        Appendable -> mismatch
        CompAppend -> mismatch
        Comparable ->
            do  comparableOccursCheck context
                unifyComparableRecursive a
                unifyComparableRecursive b
                merge context (Structure flatType)

    Triple1 a b c ->
      case super of
        Number     -> mismatch
        Appendable -> mismatch
        CompAppend -> mismatch
        Comparable ->
            do  comparableOccursCheck context
                unifyComparableRecursive a
                unifyComparableRecursive b
                unifyComparableRecursive c
                merge context (Structure flatType)

    _ ->
      mismatch
  where
    -- (ATTACH A3) a custom type that has the members of the variable's kind (A4b: and the arguments a derived
    -- `compare` needs comparable)
    custom home name args =
      do  allowed <- customOk super home name
          case allowed of
            Nothing -> mismatch
            Just [] -> merge context (Structure flatType)
            Just positions ->
              do  comparableOccursCheck context
                  mapM_ unifyComparableRecursive [ a | (i, a) <- zip [0 ..] args, i `elem` positions ]
                  merge context (Structure flatType)

    -- (A4b) a built-in container whose parts are comparable
    container parts =
      do  allowed <- containerOk super
          if allowed
            then
              do  comparableOccursCheck context
                  mapM_ unifyComparableRecursive parts
                  merge context (Structure flatType)
            else mismatch


-- | (A4b) a record is comparable only when it is closed (its extension is the empty record, or a record that is): the
-- fields of the extension, Nothing for an open record (a row variable could add a field that is not comparable)
closedFields :: Variable -> Unify (Maybe [Variable])
closedFields ext =
  Unify $ \vars ok _ ->
    do  let go var =
              do  (Descriptor content _ _ _) <- UF.get var
                  case content of
                    Structure EmptyRecord1 -> return (Just [])
                    Structure (Record1 fs e) -> fmap (fmap (Map.elems fs ++)) (go e)
                    Alias _ _ _ real -> go real
                    _ -> return Nothing
        ok vars =<< go ext


-- | (A4b) the built-in containers that are comparable when their parts are (records are matched apart): the parts.
-- The `Vector` is the overlay's (`author/project:Vector.Vector`, as Canonicalize.Derive recognizes it).
comparableContainer :: ModuleName.Canonical -> T.Name -> [Variable] -> Maybe [Variable]
comparableContainer home name args =
  if not (null args) && Members.typeId home name `elem` comparableContainerIds
    then Just args
    else Nothing


comparableContainerIds :: [String]
comparableContainerIds =
  [ "elm/core:Maybe.Maybe", "elm/core:Result.Result", "elm/core:Array.Array", "elm/core:Dict.Dict", "elm/core:Set.Set"
  , "author/project:Vector.Vector"
  ]


-- TODO: is there some way to avoid doing this?
-- Do type classes require occurs checks?
comparableOccursCheck :: Context -> Unify ()
comparableOccursCheck (Context _ _ var _) =
  Unify $ \vars ok err ->
    do  hasOccurred <- Occurs.occurs var
        if hasOccurred
          then err vars ()
          else ok vars ()


unifyComparableRecursive :: Variable -> Unify ()
unifyComparableRecursive var =
  do  compVar <- register $
        do  (Descriptor _ rank _ _) <- UF.get var
            UF.fresh $ Descriptor (Type.unnamedFlexSuper Comparable) rank noMark Nothing
      guardedUnify compVar var



-- UNIFY ALIASES


unifyAlias :: Context -> ModuleName.Canonical -> T.Name -> [(T.Var, Variable)] -> Variable -> Content -> Unify ()
unifyAlias context home name args realVar otherContent =
  case otherContent of
    FlexVar _ ->
      merge context (Alias home name args realVar)

    FlexSuper _ _ ->
      subUnify realVar (_second context)

    RigidVar _ ->
      subUnify realVar (_second context)

    RigidSuper _ _ ->
      subUnify realVar (_second context)

    Alias otherHome otherName otherArgs otherRealVar ->
      if name == otherName && home == otherHome then
        Unify $ \vars ok err ->
          let
            ok1 vars1 () =
              case merge context otherContent of
                Unify k ->
                  k vars1 ok err
          in
          unifyAliasArgs vars context args otherArgs ok1 err

      else
        subUnify realVar otherRealVar

    Structure _ ->
      subUnify realVar (_second context)

    Error ->
      merge context Error


unifyAliasArgs :: Vars -> Context -> [(T.Var,Variable)] -> [(T.Var,Variable)] -> (Vars -> () -> Check (Slice.Step Answer)) -> (Vars -> () -> Check (Slice.Step Answer)) -> Check (Slice.Step Answer)
unifyAliasArgs vars context args1 args2 ok err =
  case args1 of
    (_,arg1):others1 ->
      case args2 of
        (_,arg2):others2 ->
          case subUnify arg1 arg2 of
            Unify k ->
              k vars
                (\vs () -> unifyAliasArgs vs context others1 others2 ok err)
                (\vs () -> unifyAliasArgs vs context others1 others2 err err)

        _ ->
          err vars ()

    [] ->
      case args2 of
        [] ->
          ok vars ()

        _ ->
          err vars ()



-- UNIFY STRUCTURES


unifyStructure :: Context -> FlatType -> Content -> Content -> Unify ()
unifyStructure context flatType content otherContent =
  case otherContent of
    FlexVar _ ->
        merge context content

    FlexSuper super _ ->
        unifyFlexSuperStructure (reorient context) super flatType

    RigidVar _ ->
        mismatch

    RigidSuper _ _ ->
        mismatch

    Alias _ _ _ realVar ->
        subUnify (_first context) realVar

    Structure otherFlatType ->
        case (flatType, otherFlatType) of
          (App1 home name args, App1 otherHome otherName otherArgs) | home == otherHome && name == otherName ->
              Unify $ \vars ok err ->
                let
                  ok1 vars1 () =
                    case merge context otherContent of
                      Unify k ->
                        k vars1 ok err
                in
                unifyArgs vars context args otherArgs ok1 err

          (Fun1 arg1 res1, Fun1 arg2 res2) ->
              do  subUnify arg1 arg2
                  subUnify res1 res2
                  merge context otherContent

          (EmptyRecord1, EmptyRecord1) ->
              merge context otherContent

          (Record1 fields ext, EmptyRecord1) | Map.null fields ->
              subUnify ext (_second context)

          (EmptyRecord1, Record1 fields ext) | Map.null fields ->
              subUnify (_first context) ext

          (Record1 fields1 ext1, Record1 fields2 ext2) ->
              Unify $ \vars ok err ->
                do  structure1 <- gatherFields fields1 ext1
                    structure2 <- gatherFields fields2 ext2
                    case unifyRecord context structure1 structure2 of
                      Unify k ->
                        k vars ok err

          (Pair1 a b, Pair1 x y) ->
              do  subUnify a x
                  subUnify b y
                  merge context otherContent

          (Triple1 a b c, Triple1 x y z) ->
              do  subUnify a x
                  subUnify b y
                  subUnify c z
                  merge context otherContent

          (Unit1, Unit1) ->
              merge context otherContent

          _ ->
              mismatch

    Error ->
        merge context Error



-- UNIFY ARGS


unifyArgs :: Vars -> Context -> [Variable] -> [Variable] -> (Vars -> () -> Check (Slice.Step Answer)) -> (Vars -> () -> Check (Slice.Step Answer)) -> Check (Slice.Step Answer)
unifyArgs vars context args1 args2 ok err =
  case args1 of
    arg1:others1 ->
      case args2 of
        arg2:others2 ->
          case subUnify arg1 arg2 of
            Unify k ->
              k vars
                (\vs () -> unifyArgs vs context others1 others2 ok err)
                (\vs () -> unifyArgs vs context others1 others2 err err)

        _ ->
          err vars ()

    [] ->
      case args2 of
        [] ->
          ok vars ()

        _ ->
          err vars ()



-- UNIFY RECORDS


unifyRecord :: Context -> RecordStructure -> RecordStructure -> Unify ()
unifyRecord context (RecordStructure fields1 ext1) (RecordStructure fields2 ext2) =
  let
    sharedFields = Map.intersectionWith (,) fields1 fields2
    uniqueFields1 = Map.difference fields1 fields2
    uniqueFields2 = Map.difference fields2 fields1
  in
  if Map.null uniqueFields1 then

    if Map.null uniqueFields2 then
      do  subUnify ext1 ext2
          unifySharedFields context sharedFields Map.empty ext1

    else
      do  subRecord <- fresh context (Structure (Record1 uniqueFields2 ext2))
          subUnify ext1 subRecord
          unifySharedFields context sharedFields Map.empty subRecord

  else

    if Map.null uniqueFields2 then
      do  subRecord <- fresh context (Structure (Record1 uniqueFields1 ext1))
          subUnify subRecord ext2
          unifySharedFields context sharedFields Map.empty subRecord

    else
      do  sameExt <- sameVariable ext1 ext2
          -- { r | a : x } against { r | b : y } with the same row r: r would have to contain
          -- the fields of both sides again and again, an infinite type (each round
          -- of this unifier would only create fresh variables and start over)
          if sameExt then abortRunaway True else return ()
          let otherFields = Map.union uniqueFields1 uniqueFields2
          ext <- fresh context Type.unnamedFlexVar
          sub1 <- fresh context (Structure (Record1 uniqueFields1 ext))
          sub2 <- fresh context (Structure (Record1 uniqueFields2 ext))
          subUnify ext1 sub2
          subUnify sub1 ext2
          unifySharedFields context sharedFields otherFields ext


-- the same row variable that can still be unified (a rigid one gives an ordinary mismatch)
sameVariable :: Variable -> Variable -> Unify Bool
sameVariable v1 v2 =
  Unify $ \vars ok _ ->
    do  same <- UF.equivalent v1 v2
        (Descriptor content _ _ _) <- UF.get v1
        ok vars $
          same &&
            case content of
              FlexVar _ -> True
              FlexSuper _ _ -> True
              _ -> False


abortRunaway :: Bool -> Unify ()
abortRunaway isCycle =
  Unify $ \_ _ _ ->
    return (Slice.Done (Runaway isCycle))


unifySharedFields :: Context -> Map.Map N.Name (Variable, Variable) -> Map.Map N.Name Variable -> Variable -> Unify ()
unifySharedFields context sharedFields otherFields ext =
  do  matchingFields <- Map.traverseMaybeWithKey unifyField sharedFields
      if Map.size sharedFields == Map.size matchingFields
        then merge context (Structure (Record1 (Map.union matchingFields otherFields) ext))
        else mismatch


unifyField :: N.Name -> (Variable, Variable) -> Unify (Maybe Variable)
unifyField _ (actual, expected) =
  Unify $ \vars ok _ ->
    case subUnify actual expected of
      Unify k ->
        k vars
          (\vs () -> ok vs (Just actual))
          (\vs () -> ok vs Nothing)



-- GATHER RECORD STRUCTURE


data RecordStructure =
  RecordStructure
    { _fields :: Map.Map N.Name Variable
    , _extension :: Variable
    }


-- The extension chain of a record can be cyclic (a row variable that was unified with
-- a record that contains it, as in `Tricky x x` with `Tricky { r | a : Int } { r | b : Int }`).
-- The chain stops at the first variable that was already visited, so that gathering
-- terminates; the occurs check reports the cycle afterwards (elm/compiler#2106 and others).
gatherFields :: Map.Map N.Name Variable -> Variable -> Check RecordStructure
gatherFields =
  gatherFieldsHelp []


gatherFieldsHelp :: [Variable] -> Map.Map N.Name Variable -> Variable -> Check RecordStructure
gatherFieldsHelp seen fields variable =
  if elem variable seen then
    return (RecordStructure fields variable)
  else
  do  (Descriptor content _ _ _) <- UF.get variable
      let newSeen = variable : seen
      case content of
        Structure (Record1 subFields subExt) ->
            gatherFieldsHelp newSeen (Map.union fields subFields) subExt

        Alias _ _ _ var ->
            -- TODO may be dropping useful alias info here
            gatherFieldsHelp newSeen fields var

        _ ->
            return (RecordStructure fields variable)

