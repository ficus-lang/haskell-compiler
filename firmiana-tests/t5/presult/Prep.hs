module Main where

-- Haskell only: the interfaces that presult/ResultCases.hs reads, one file for each project. Each line of the standard input is
-- "OUT FILE ...": the result, and the files it is made from: artifacts-firmiana.dat of a package, or NAME.elmi of the project.

import Control.Monad (foldM, forM_)
import qualified Data.ByteString as BS
import qualified Data.ByteString.Builder as B
import qualified Data.List as List
import qualified Data.Map.Strict as Map
import qualified System.FilePath as FP
import qualified System.IO as IO

import qualified AST.Optimized as Opt
import qualified AST.Prim.Module as Module
import qualified Bytes.Decode as D
import qualified Bytes.Encode as E
import qualified Elm.Interface as I
import qualified Elm.Package as Pkg
import qualified Elm.Version as V
import qualified String as S


main :: IO ()
main =
  do  text <- getContents
      forM_ (map words (lines text)) $ \line ->
        case line of
          [] -> return ()
          out : files ->
            do  ifaces <- foldM add Map.empty files
                IO.withBinaryFile out IO.WriteMode $ \h -> B.hPutBuilder h (E.dict32 Module.eName I.eInterface ifaces)


add :: Map.Map Module.Name I.Interface -> FilePath -> IO (Map.Map Module.Name I.Interface)
add known file =
  if ".elmi" `List.isSuffixOf` file then
    do  read_ <- D.fromFile I.dInterface file
        let name = Module.fromString (S.fromChars (map (\c -> if c == '-' then '.' else c) (FP.takeBaseName file)))
        either (fail . ((file ++ ": ") ++)) (\i -> return (Map.insert name i known)) read_
  else
    do  bytes <- BS.readFile file
        read_ <- D.fromByteString artifacts (afterStamp bytes)
        either (fail . ((file ++ ": ") ++)) (\new -> return (Map.union known (Map.mapMaybe public new))) read_


-- CACHE-4: the header of Firmiana.CacheStamp (four bytes 0xFF and one line) is before the content
afterStamp :: BS.ByteString -> BS.ByteString
afterStamp bytes =
  if BS.take 4 bytes == BS.pack [255, 255, 255, 255] then BS.drop 1 (BS.dropWhile (/= 10) bytes) else bytes


-- as Elm.Details.dArtifactCache
artifacts :: D.Decoder (Map.Map Module.Name I.DependencyInterface)
artifacts =
  do  _ <- D.set32 (D.dict32 Pkg.dName V.dVersion)
      ifaces <- D.dict32 Module.dName I.dDependencyInterface
      _ <- Opt.dGlobalGraph
      return ifaces


public :: I.DependencyInterface -> Maybe I.Interface
public d =
  case d of
    I.Public i -> Just i
    I.Private _ _ _ -> Nothing
