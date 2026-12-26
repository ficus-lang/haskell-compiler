module Terminal.Internal
  ( Command(..)
  , toName
  , Summary(..)
  , Flags(..)
  , Flag(..)
  , FlagInfo(..)
  , toFlagName
  , Parser(..)
  , Args(..)
  , CompleteArgs(..)
  , ArgsForm(..)
  , RequiredArgs(..)
  -- errors
  , Error(..)
  , ArgError(..)
  , FlagError(..)
  , Expectation(..)
  -- reading
  , Chomper(..)
  , Step(..)
  , Chunk(..)
  , Suggest(..)
  )
  where


-- T5-A7: a command line without GADTs or existential types, which Firmiana does not have: a command, its arguments and its flags
-- hold what the help shows and the function that reads them. The types of the values that are read appear only in those
-- functions.


import Text.PrettyPrint.ANSI.Leijen (Doc)



-- COMMAND


data Command =
  Command
    { _name :: String
    , _summary :: Summary
    , _details :: String
    , _example :: Doc
    , _argForms :: [ArgsForm]
    , _flagInfos :: [FlagInfo]
    -- the suggestions at the argument of this index, and the callback applied to what was read
    , _read :: Maybe Int -> [String] -> (IO [String], Either Error (IO ()))
    }


toName :: Command -> String
toName =
  _name



{-| The information that shows when you run the executable with no arguments.
If you say it is `Common`, you need to tell people what it does. Try to keep
it to two or three lines. If you say it is `Uncommon` you can rely on `Details`
for a more complete explanation.
-}
data Summary = Common String | Uncommon



-- FLAGS


data Flags a =
  Flags [FlagInfo] (Chomper FlagError a)      -- in the order of their declaration


data Flag a =
  Flag FlagInfo (Chomper FlagError a)


data FlagInfo
  = OnOffInfo String String                   -- name, description
  | ValueInfo String String String            -- name, what the value is, description


toFlagName :: FlagInfo -> String
toFlagName info =
  case info of
    OnOffInfo name _ -> name
    ValueInfo name _ _ -> name



-- PARSERS


data Parser a =
  Parser
    { _singular :: String
    , _plural :: String
    , _parser :: String -> Maybe a
    , _suggest :: String -> IO [String]
    , _examples :: String -> IO [String]
    }



-- ARGS


newtype Args a =
  Args [CompleteArgs a]


data CompleteArgs args =
  CompleteArgs ArgsForm (Suggest -> [Chunk] -> (Suggest, Either ArgError args))


-- what the help shows: the names of the required arguments, and of the optional or repeated ones
data ArgsForm =
  ArgsForm [String] [String]


-- the names, and the reading function of the number of arguments on the command line
data RequiredArgs a =
  RequiredArgs [String] (Int -> Chomper ArgError a)



-- ERRORS


data Error
  = BadArgs [ArgError]
  | BadFlag FlagError


data ArgError
  = ArgMissing Expectation
  | ArgBad String Expectation
  | ArgExtras [String]


data FlagError
  = FlagWithValue String String
  | FlagWithBadValue String String Expectation
  | FlagWithNoValue String Expectation
  | FlagUnknown String [FlagInfo]


-- what was expected, and examples of it
data Expectation =
  Expectation String (IO [String])



-- CHOMPER


newtype Chomper x a =
  Chomper (Suggest -> [Chunk] -> Step x a)


data Step x a
  = Ok Suggest [Chunk] a
  | Err Suggest x


data Chunk =
  Chunk
    { _index :: Int
    , _chunk :: String
    }


data Suggest
  = NoSuggestion
  | Suggest Int
  | Suggestions (IO [String])


instance Functor (Chomper x) where
  fmap func (Chomper chomper) =
    Chomper $ \i w ->
      case chomper i w of
        Ok s1 cs1 value ->
          Ok s1 cs1 (func value)

        Err s1 x ->
          Err s1 x


instance Applicative (Chomper x) where
  pure value =
    Chomper $ \ss cs ->
      Ok ss cs value

  (<*>) (Chomper funcChomper) (Chomper argChomper) =
    Chomper $ \s cs ->
      case funcChomper s cs of
        Err s1 x ->
          Err s1 x

        Ok s1 cs1 func ->
          case argChomper s1 cs1 of
            Err s2 x ->
              Err s2 x

            Ok s2 cs2 value ->
              Ok s2 cs2 (func value)


instance Monad (Chomper x) where
  return = pure

  (>>=) (Chomper aChomper) callback =
    Chomper $ \s cs ->
      case aChomper s cs of
        Err s1 x ->
          Err s1 x

        Ok s1 cs1 a ->
          case callback a of
            Chomper bChomper -> bChomper s1 cs1
