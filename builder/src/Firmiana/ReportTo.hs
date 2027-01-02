-- | REBRAND-1: where a user reports a problem: the issues of the public repository.
--
-- There is a second copy of it: the hand written module firmiana-tools/t5/kernel/Builder/File.fmn of the
-- self-hosted compiler (its "Corrupt File" report, the twin of File.readBinary's). Change it with this one.
module Firmiana.ReportTo
  ( reportWhere
  )
  where


-- | it follows "report it": "report it at https://...". One word with no spaces, so it is never broken over two lines.
reportWhere :: String
reportWhere =
  "at https://github.com/firmiana-lang/haskell-compiler/issues"
