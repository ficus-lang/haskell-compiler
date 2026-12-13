module KernelCodes where

-- T5-src2: a Char as its number (a surrogate too), its text in JavaScript, the context that a fork adds to an exception, and the
-- trace that pure code writes.

import qualified Control.Exception as E
import qualified System.Exit as Exit

import qualified Bytes.Encode as Encode
import qualified Ficus.ResolveTrace as ResolveTrace
import qualified Generate.JavaScript.CharLiteral as CharLiteral
import qualified KernelShow as Show
import qualified ThreadSafe.Context as Context
import qualified ThreadSafe.Fork as Fork


codeLines :: IO [String]
codeLines =
  do  one <- failing (userError "boom")
      let exits = Exit.ExitFailure 3
      inner <- failed (Fork.fork "in module A" (E.throwIO (userError "boom")) >>= Fork.await)
      twice <- failed (Fork.fork "in module B" (Fork.fork "in module A" (E.throwIO (userError "boom")) >>= Fork.await) >>= Fork.await)
      plain <- failed (Fork.fork_ (E.throwIO (userError "boom")) >>= Fork.await)
      exit <- failed (Fork.fork "in module A" (Exit.exitWith exits) >>= Fork.await)
      bare <- failed (Exit.exitWith exits)
      ok <- Fork.fork "in module A" (return (7 :: Int)) >>= Fork.await
      traced <- traceLines
      return
        [ "bytes " ++ Show.list (Show.builder . Encode.codePoint) edges
        , "bytes of all " ++ Show.list (\block -> Show.builder (mconcat (map Encode.codePoint (codes block)))) [0 .. 543]
        , "javascript " ++ Show.list (Show.builder . CharLiteral.toBuilder) ([0 .. 130] ++ edges)
        , "javascript of all " ++ Show.list (\block -> Show.builder (mconcat (map CharLiteral.toBuilder (codes block)))) [0 .. 543]
        , "context " ++ one, "context " ++ about inner, "context " ++ about twice, "context " ++ about plain, "context " ++ about exit, "context " ++ about bare
        , "result " ++ show ok
        , "trace " ++ traced
        ]


edges :: [Int]
edges =
  [0x7F, 0x80, 0x7FF, 0x800, 0xD7FF, 0xD800, 0xD801, 0xDABC, 0xDBFF, 0xDC00, 0xDFFF, 0xE000, 0xFFFD, 0xFFFF, 0x10000, 0x1F600, 0x10FFFF]


codes :: Int -> [Int]
codes block =
  [block * 2048 .. block * 2048 + 2047]


failing :: E.IOException -> IO String
failing x =
  do  result <- failed (E.throwIO x)
      return (about (fmap (Context.recrashWith "first") result) ++ about (fmap (Context.recrashWith "second" . Context.recrashWith "first") result))


failed :: IO a -> IO (Maybe E.SomeException)
failed action =
  do  result <- E.try action
      case result of
        Left x -> return (Just x)
        Right _ -> return Nothing


about :: Maybe E.SomeException -> String
about result =
  case result of
    Just x -> show x ++ Show.bool (Context.isExit x) ++ Show.bool (Context.isInterrupt x)
    Nothing -> "-"


-- | the program is started with FIC_RESOLVE_TRACE=trace.txt, and the file may be there from the run before
traceLines :: IO String
traceLines =
  do  let value = ResolveTrace.emit ["c\tone", "c\ttwo"] (40 + length edges)
          nothing = ResolveTrace.emit [] value
      text <- value `seq` nothing `seq` E.evaluate nothing >>= \n -> fmap ((show n ++ " ") ++) (readFile "trace.txt")
      return (Show.bool ResolveTrace.enabled ++ show value ++ concatMap (map tab) (lastTwo (lines text)))
  where
    tab c = if c == '\t' then '|' else c
    lastTwo ls = drop (length ls - 2) ls
