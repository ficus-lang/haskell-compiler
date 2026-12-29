-- | REBRAND-1: where a user reports a problem. At the beta only this text changes.
--
-- There is a second copy of it: the hand written module firmiana-tools/t5/kernel/Builder/File.fmn of the
-- self-hosted compiler (its "Corrupt File" report, the twin of File.readBinary's). Change it with this one.
module Firmiana.ReportTo
  ( reportWhere
  )
  where


-- | it follows "report it": "report it as README-TESTERS.md says"
reportWhere :: String
reportWhere =
  "as README-TESTERS.md says"
