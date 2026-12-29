{-# OPTIONS_GHC -Wall #-}
{-# LANGUAGE TemplateHaskell #-}
module Firmiana.Mono.HostServices
  ( knownServices
  , wrapperFiles
  , wrapperModuleNames
  , wrapperNeedsJson
  )
  where


-- Firmiana GUI-R3b (gui-host docs/GUI-E-DESIGN.md, section 1): the wrappers of the GUI host's services, `Firmiana.Host.Dialog` (open, save)
-- and `Firmiana.Host.File` (read, write), and the one list of the service names that the GUI host knows (used by the "allow" decoder and
-- the collector, Firmiana.Mono.GuiAllow).
--
-- The wrappers are overlay modules like `Firmiana.Host`, importable from `.fmn` modules only. They use elm/json, so they are written
-- only to projects whose manifest lists it; a module of the same name in the project wins (the project's source directories come
-- first).


import Firmiana.Mono.Embed (embedFiles)


-- | the services of the GUI host (section 1 of the design); a name that is not here is no service
knownServices :: [String]
knownServices =
  [ "dialog.open", "dialog.save", "file.read", "file.write" ]


-- | (file below the overlay directory, source)
wrapperFiles :: [(FilePath, String)]
wrapperFiles =
  [ ("Firmiana/Host/Dialog.fmn", $(embedFiles [ "overlay/Firmiana/Host/Dialog.fmn" ]))
  , ("Firmiana/Host/File.fmn", $(embedFiles [ "overlay/Firmiana/Host/File.fmn" ]))
  ]


-- | the modules of the wrappers
wrapperModuleNames :: [String]
wrapperModuleNames =
  [ "Firmiana.Host.Dialog", "Firmiana.Host.File" ]


-- | the hint of the import error for a wrapper that was not written because the project does not list elm/json
wrapperNeedsJson :: String -> String
wrapperNeedsJson name =
  "`" ++ name ++ "` is a Firmiana module of the GUI host's services. It uses elm/json, so it is there only when the \"dependencies\" of\
  \ your elm.json list \"elm/json\" (`fmn install elm/json`), and only for `.fmn` modules."
