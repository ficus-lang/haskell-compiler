module KernelLoopback where

-- WIN-FIX1: Develop.LoopbackHost (terminal/src), the forms of ::1 in the Host of a request to `reactor`. Unit cases: each line
-- says what the answer must be and ends with ok, or WRONG (pilots.py fails on WRONG; Haskell and Firmiana print the same lines).

import qualified Develop.LoopbackHost as L


-- | the text between [ and ] (lowered by Develop.Rules), and whether it is ::1
literals :: [(String, Bool)]
literals =
  [ ("::1", True), ("0:0:0:0:0:0:0:1", True), ("0000:0000:0000:0000:0000:0000:0000:0001", True), ("0::1", True), ("::0:1", True)
  , ("0:0:0::0:0:1", True), ("::0001", True), ("0:0:0:0:0:0:0:01", True), ("0:0:0:0:0:0::1", True), ("::0.0.0.1", True)
  , ("0:0:0:0:0:0:0.0.0.1", True), ("::1%1", True), ("::1%251", True), ("::1%25lo0", True), ("::1%eth0", True), ("::1%ETH0", True)
  , ("0:0:0:0:0:0:0:1%0", True), ("::1%a.b_c~d-e", True)
  , ("", False), ("::", False), ("::2", False), ("::1:0", False), ("1::", False), ("::1:1", False), ("1::1", False)
  , ("::ffff:127.0.0.1", False), ("::ffff:7f00:1", False), ("0:0:0:0:0:0:0:0:1", False), ("0:0:0:0:0:0:1", False), ("::1::", False)
  , (":::1", False), ("::00001", False), ("::1%", False), ("::1%a b", False), ("::1%/x", False), ("::1%a]", False), ("::0.0.0.01", False)
  , ("::0.0.0.256", False), ("::0.0.1", False), ("0.0.0.1::", False), ("0.0.0.1::1", False), ("localhost", False), ("127.0.0.1", False)
  , ("::1 ", False), (" ::1", False), ("[::1]", False), ("0:0:0:0:0:0:0:1:", False), (":0:0:0:0:0:0:0:1", False), ("::g", False)
  , ("::1%%", True), ("0:0:0:0:0:0:0:1::", False), ("::-1", False), ("::+1", False), ("::0x1", False), ("::1.0", False)
  ]


loopbackLines :: [String]
loopbackLines =
  map literalLine literals ++ map shownLine ["localhost:8000", "a\tb\r\n", "\233t\233", replicate 201 'x', ""]


literalLine :: (String, Bool) -> String
literalLine (text, want) =
  let
    got = L.isLoopbackLiteral text
  in
  "[" ++ text ++ "] " ++ yesNo got ++ (if got == want then " ok" else " WRONG, must be " ++ yesNo want)


shownLine :: String -> String
shownLine text =
  "shown " ++ L.shown text


yesNo :: Bool -> String
yesNo b =
  if b then "loopback" else "not loopback"
