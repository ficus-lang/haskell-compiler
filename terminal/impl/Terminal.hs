{-# OPTIONS_GHC -fno-warn-x-partial #-}
module Terminal
  ( app
  , Command, command
  , Summary(..)
  , Flags, noFlags, flags, (|--)
  , Flag, flag, onOff
  , Parser(..)
  , Args, noArgs, required, optional, zeroOrMore, oneOrMore, oneOf
  , require0, require1, require2, require3, require4, require5
  , RequiredArgs, args, exactly, (!), (?), (...)
  )
  where


import qualified Data.List as List
import qualified Data.Maybe as Maybe
import qualified System.Directory as Dir
import qualified System.Environment as Env
import qualified System.Exit as Exit
import qualified System.FilePath as FP
import System.FilePath ((</>))
import GHC.IO.Encoding (setLocaleEncoding, utf8)
import System.IO (hPutStr, hPutStrLn, stderr, stdout)
import GHC.IO.Handle (hIsTerminalDevice)
import qualified Text.PrettyPrint.ANSI.Leijen as P
import qualified Text.Read as Read

import qualified Firmiana.Dist as Dist
import Terminal.Internal
import qualified Terminal.Chomp as Chomp
import qualified Terminal.Error as Error



-- COMMAND


command :: String -> Summary -> String -> P.Doc -> Args args -> Flags flags -> (args -> flags -> IO ()) -> Command
command name summary details example args_ flags_@(Flags infos _) callback =
  Command name summary details example (toForms args_) infos $ \index strings ->
    fmap (fmap (\(argsValue, flagsValue) -> callback argsValue flagsValue)) (Chomp.chomp index strings args_ flags_)


toForms :: Args a -> [ArgsForm]
toForms (Args completeArgs) =
  map (\(CompleteArgs form _) -> form) completeArgs


_command :: String -> P.Doc -> Args args -> Flags flags -> (args -> flags -> IO ()) -> IO ()
_command details example args_ flags_@(Flags infos _) callback =
  do  setLocaleEncoding utf8
      argStrings <- Env.getArgs
      case argStrings of
        ["--version"] ->
          do  hPutStrLn stdout Dist.versionText
              Exit.exitSuccess

        chunks ->
          if elem "--help" chunks then
            Error.exitWithHelp Nothing details example (toForms args_) infos

          else
            case snd $ Chomp.chomp Nothing chunks args_ flags_ of
              Right (argsValue, flagValue) ->
                callback argsValue flagValue

              Left err ->
                Error.exitWithError err



-- APP


-- | `argStrings`: the arguments of the command line (Main takes those of the program that `run` builds)
app :: P.Doc -> P.Doc -> [Command] -> [String] -> IO ()
app intro outro commands argStrings =
  do  setLocaleEncoding utf8
      case argStrings of
        [] ->
          Error.exitWithOverview intro outro commands

        ["--help"] ->
          Error.exitWithOverview intro outro commands

        ["--version"] ->
          do  hPutStrLn stdout Dist.versionText
              -- REPL-BITS: a person at a terminal also learns which compiler this is; what tools read (stdout) is as before
              outTerminal <- hIsTerminalDevice stdout
              errTerminal <- hIsTerminalDevice stderr
              if outTerminal && errTerminal
                then hPutStrLn stderr ("This is Firmiana " ++ Dist.firmianaVersion ++ "; see \"fmn version\".")
                else return ()
              Exit.exitSuccess

        -- PG-3: `help` is `--help`, and `help COMMAND` is `COMMAND --help`
        ["help"] ->
          Error.exitWithOverview intro outro commands

        "help" : given : _ ->
          case List.find (\cmd -> toName cmd == given) commands of
            Nothing ->
              Error.exitWithUnknown given (map toName commands)

            Just (Command _ _ details example forms infos _) ->
              Error.exitWithHelp (Just given) details example forms infos

        given : chunks ->
          do  case List.find (\cmd -> toName cmd == given) commands of
                Nothing ->
                  Error.exitWithUnknown given (map toName commands)

                Just (Command _ _ details example forms infos readArgs) ->
                  if elem "--help" chunks then
                    Error.exitWithHelp (Just given) details example forms infos

                  else
                    case snd $ readArgs Nothing chunks of
                      Right run ->
                        run

                      Left err ->
                        Error.exitWithError err



-- AUTO-COMPLETE


_maybeAutoComplete :: [String] -> (Int -> [String] -> IO [String]) -> IO ()
_maybeAutoComplete argStrings getSuggestions =
  if length argStrings /= 3 then
    return ()
  else
    do  maybeLine <- Env.lookupEnv "COMP_LINE"
        case maybeLine of
          Nothing ->
            return ()

          Just line ->
            do  (index, chunks) <- getCompIndex line
                suggestions <- getSuggestions index chunks
                hPutStr stdout (unlines suggestions)
                Exit.exitFailure


getCompIndex :: String -> IO (Int, [String])
getCompIndex line =
  do  maybePoint <- Env.lookupEnv "COMP_POINT"
      case Read.readMaybe =<< maybePoint of
        Nothing ->
          do  let chunks = words line
              return (length chunks, chunks)

        Just point ->
          let
            groups = List.groupBy grouper (zip line [0..])
            rawChunks = drop 1 (filter (all (not . isSpace . fst)) groups)
          in
          return
            ( findIndex 1 point rawChunks
            , map (map fst) rawChunks
            )


grouper :: (Char, Int) -> (Char, Int) -> Bool
grouper (c1, _) (c2, _) =
  isSpace c1 == isSpace c2


isSpace :: Char -> Bool
isSpace char =
  char == ' ' || char == '\t' || char == '\n'


findIndex :: Int -> Int -> [[(Char,Int)]] -> Int
findIndex index point chunks =
  case chunks of
    [] ->
      index

    chunk:cs ->
      let
        lo = snd (head chunk)
        hi = snd (last chunk)
      in
      if point < lo then
        0
      else if point <= hi + 1 then
        index
      else
        findIndex (index + 1) point cs


_complexSuggest :: [Command] -> Int -> [String] -> IO [String]
_complexSuggest commands index strings =
  case strings of
    [] ->
      return (map toName commands)

    given : chunks ->
      if index == 1 then
        return (filter (List.isPrefixOf given) (map toName commands))
      else
        case List.find (\cmd -> toName cmd == given) commands of
          Nothing ->
            return []

          Just cmd ->
            fst $ _read cmd (Just (index-1)) chunks



-- FLAGS


{-|-}
noFlags :: Flags ()
noFlags =
  flags ()


{-|-}
flags :: a -> Flags a
flags value =
  Flags [] (return value)


{-|-}
(|--) :: Flags (a -> b) -> Flag a -> Flags b
(|--) (Flags infos funcChomper) (Flag info argChomper) =
  Flags (infos ++ [info]) $
    do  func <- funcChomper
        arg <- argChomper
        return (func arg)



-- FLAG


{-|-}
flag :: String -> Parser a -> String -> Flag (Maybe a)
flag name parser description =
  Flag (ValueInfo name (_singular parser) description) (Chomp.chompNormalFlag name parser)


{-|-}
onOff :: String -> String -> Flag Bool
onOff name description =
  Flag (OnOffInfo name description) (Chomp.chompOnOffFlag name)



-- FANCY ARGS


{-|-}
args :: a -> RequiredArgs a
args value =
  RequiredArgs [] (\_ -> return value)


{-|-}
exactly :: RequiredArgs a -> Args a
exactly (RequiredArgs names chompRequired) =
  Args [CompleteArgs (ArgsForm names []) (\suggest chunks ->
    Chomp.chompExactly suggest chunks (chompRequired (length chunks)))]


{-|-}
(!) :: RequiredArgs (a -> b) -> Parser a -> RequiredArgs b
(!) (RequiredArgs names chompRequired) parser =
  RequiredArgs (names ++ [_singular parser]) $ \numChunks ->
    do  func <- chompRequired numChunks
        arg <- Chomp.chompArg numChunks parser
        return (func arg)


{-|-}
(?) :: RequiredArgs (Maybe a -> b) -> Parser a -> Args b
(?) (RequiredArgs names chompRequired) optionalArg =
  Args [CompleteArgs (ArgsForm names ["optional " ++ _singular optionalArg]) (\suggest chunks ->
    Chomp.chompOptional suggest chunks (chompRequired (length chunks)) optionalArg)]


{-|-}
(...) :: RequiredArgs ([a] -> b) -> Parser a -> Args b
(...) (RequiredArgs names chompRequired) repeatedArg =
  Args [CompleteArgs (ArgsForm names ["zero or more " ++ _plural repeatedArg]) (\suggest chunks ->
    Chomp.chompMultiple suggest chunks (chompRequired (length chunks)) repeatedArg)]


{-|-}
oneOf :: [Args a] -> Args a
oneOf listOfArgs =
  Args (concatMap (\(Args a) -> a) listOfArgs)



-- SIMPLE ARGS


{-|-}
noArgs :: Args ()
noArgs =
  exactly (args ())


{-|-}
required :: Parser a -> Args a
required parser =
  require1 id parser


{-|-}
optional :: Parser a -> Args (Maybe a)
optional parser =
  args id ? parser


{-|-}
zeroOrMore :: Parser a -> Args [a]
zeroOrMore parser =
  args id ... parser


{-|-}
oneOrMore :: Parser a -> Args (a, [a])
oneOrMore parser =
  args (,) ! parser ... parser


{-|-}
require0 :: args -> Args args
require0 value =
  exactly (args value)


{-|-}
require1 :: (a -> args) -> Parser a -> Args args
require1 func a =
  exactly (args func ! a)


{-|-}
require2 :: (a -> b -> args) -> Parser a -> Parser b -> Args args
require2 func a b =
  exactly (args func ! a ! b)


{-|-}
require3 :: (a -> b -> c -> args) -> Parser a -> Parser b -> Parser c -> Args args
require3 func a b c =
  exactly (args func ! a ! b ! c)


{-|-}
require4 :: (a -> b -> c -> d -> args) -> Parser a -> Parser b -> Parser c -> Parser d -> Args args
require4 func a b c d =
  exactly (args func ! a ! b ! c ! d)


{-|-}
require5 :: (a -> b -> c -> d -> e -> args) -> Parser a -> Parser b -> Parser c -> Parser d -> Parser e -> Args args
require5 func a b c d e =
  exactly (args func ! a ! b ! c ! d ! e)



-- SUGGEST FILES


{-| Helper for creating custom `Parser` values. It will suggest directories and
file names:

    suggestFiles []             -- suggests any file
    suggestFiles ["elm"]        -- suggests only .elm files
    suggestFiles ["js","html"]  -- suggests only .js and .html files

Notice that you can limit the suggestion by the file extension! If you need
something more elaborate, you can implement a function like this yourself that
does whatever you need!
-}
_suggestFiles :: [String] -> String -> IO [String]
_suggestFiles extensions string =
  let
    (dir, start) =
      FP.splitFileName string
  in
  do  content <- Dir.getDirectoryContents dir
      Maybe.catMaybes
        <$> traverse (isPossibleSuggestion extensions start dir) content


isPossibleSuggestion :: [String] -> String -> FilePath -> FilePath -> IO (Maybe FilePath)
isPossibleSuggestion extensions start dir path =
  if List.isPrefixOf start path then
    do  isDir <- Dir.doesDirectoryExist (dir </> path)
        return $
          if isDir then
            Just (path ++ "/")
          else if isOkayExtension path extensions then
            Just path
          else
            Nothing
  else
    return Nothing


isOkayExtension :: FilePath -> [String] -> Bool
isOkayExtension path extensions =
  null extensions || elem (FP.takeExtension path) extensions

