{-# OPTIONS_GHC -Wall #-}
module Firmiana.TypesFile
  ( write
  )
  where


-- Firmiana: write the `.types` dump of one module (shared by Build for project
-- modules and Details for package modules), and keep the facts that were found with it.
--
-- CS-3: the text is made and written only when it was asked for (Flags.setTypesText), or when the module has a problem: the message
-- names the lines of the file.


import qualified Data.ByteString.Builder as BB
import System.IO (hPutStrLn, stderr)

import qualified AST.Canonical as Can
import qualified AST.Prim.Module as Module
import qualified File
import qualified Firmiana.Flags as Flags
import qualified Firmiana.Mono.Facts as Facts
import qualified Firmiana.Mono.Modules as Modules
import qualified Type.Dump as Dump
import qualified Type.Readout as Typed


write :: Bool -> File.Writer t -> FilePath -> Module.Name -> Can.Module -> Typed.Typed -> IO ()
write isProject writer path name canonical typed =
  do  asked <- Flags.getTypesText
      let result = Dump.render asked canonical typed
      keep <- Flags.getKeepModules
      if keep then Modules.register (Modules.fromCanonical isProject canonical typed) else return ()
      Facts.register (Facts.ModuleFacts (Dump.moduleLabel canonical) isProject (Dump._defFacts result) (Dump._initFacts result) (Dump._useFacts result))
      if Dump._problems result > 0
        then hPutStrLn stderr ("type dump of " ++ Module.toChars name ++ " has " ++ show (Dump._problems result) ++ " problem(s), see the !! lines")
        else return ()
      if asked || Dump._problems result > 0
        then writeText writer path name (if asked then result else Dump.render True canonical typed)
        else return ()


writeText :: File.Writer t -> FilePath -> Module.Name -> Dump.Result -> IO ()
writeText writer path name result =
  do  let summary =
            "-- module " ++ Module.toChars name
            ++ ": problems=" ++ show (Dump._problems result)
            ++ " instances=" ++ show (Dump._matched result)
            ++ " instance-failures=" ++ show (Dump._matchFailed result)
            ++ " defaulted=" ++ show (Dump._defaulted result)
      let equality =
            "-- equality-uses: total=" ++ show (Dump._eqUses result)
            ++ " at-function=" ++ show (length (Dump._eqFunUses result))
      let funLines = map ("-- equality-at-function: " ++) (Dump._eqFunUses result)
      File.writeBuilder writer path (BB.stringUtf8 (unlines (summary : equality : funLines)) <> foldMap (\l -> BB.byteString l <> BB.char7 '\n') (Dump._text result))
