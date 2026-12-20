module Develop.LoopbackHost
  ( isLoopbackLiteral
  , shown
  )
  where

-- WIN-FIX1: the IPv6 loopback address in the Host of a request (Develop.Rules.hostAllowed), in every form that names it. A browser
-- writes it [::1], but Windows PowerShell's Invoke-WebRequest (.NET Framework's HttpWebRequest) wrote another form on a real Windows 11
-- (421 there): whatever a client writes for ::1 is taken, as the 8 groups of 16 bits: [::1], [0:0:0:0:0:0:0:1], leading zeros
-- ([0000:...:0001]), either case, the last 32 bits as an IPv4 address ([::0.0.0.1]), and a zone after % ([::1%1], RFC 6874's
-- [::1%251]); Develop.Rules lowers the case of the Host before. Any other address is not loopback here, also ::ffff:127.0.0.1 (IPv4 through IPv6) and ::. Translated by t5: plain Haskell.

import qualified Data.Char as Char
import qualified Data.List as List


-- | The text between [ and ] of a Host: ::1, in any of its forms, with or without a zone
isLoopbackLiteral :: String -> Bool
isLoopbackLiteral literal =
  let
    (address, zone) = break (== '%') literal
  in
  validZone zone && groups address == Just [0, 0, 0, 0, 0, 0, 0, 1]


-- | Nothing, or % and one or more characters that a zone may have (letters, digits, . _ ~ - and the % of %25)
validZone :: String -> Bool
validZone zone =
  case zone of
    [] ->
      True

    '%' : rest ->
      not (null rest) && all (\c -> Char.isAscii c && (Char.isAlphaNum c || elem c "._~-%")) rest

    _ ->
      False


-- | The 8 groups of an IPv6 address in text (RFC 4291 section 2.2), or Nothing
groups :: String -> Maybe [Int]
groups text =
  case splitOn "::" text of
    [whole] ->
      do  parts <- pieces True whole
          if length parts == 8 then Just parts else Nothing

    [before, after] ->
      do  front <- if null before then Just [] else pieces False before
          back <- if null after then Just [] else pieces True after
          let missing = 8 - length front - length back
          if missing >= 1 then Just (front ++ replicate missing 0 ++ back) else Nothing

    _ ->
      Nothing


-- | Groups separated by single colons; at the end of the address (`atEnd`) the last may be an IPv4 address (two groups)
pieces :: Bool -> String -> Maybe [Int]
pieces atEnd text =
  let
    parts = splitOn ":" text
    lastPart = last parts
  in
  if atEnd && elem '.' lastPart
    then
      do  front <- mapM hexGroup (init parts)
          v4 <- ipv4 lastPart
          Just (front ++ v4)
    else
      mapM hexGroup parts


hexGroup :: String -> Maybe Int
hexGroup part =
  if not (null part) && length part <= 4 && all Char.isHexDigit part
    then Just (List.foldl' (\n c -> n * 16 + Char.digitToInt c) 0 part)
    else Nothing


-- | a.b.c.d (each 0 to 255 in decimal, no leading zero: RFC 3986's dec-octet) as two groups of 16 bits
ipv4 :: String -> Maybe [Int]
ipv4 text =
  case splitOn "." text of
    [a, b, c, d] ->
      do  bytes <- mapM byte [a, b, c, d]
          case bytes of
            [w, x, y, z] -> Just [w * 256 + x, y * 256 + z]
            _ -> Nothing

    _ ->
      Nothing


byte :: String -> Maybe Int
byte part =
  if not (null part) && length part <= 3 && all Char.isDigit part && (part == "0" || take 1 part /= "0")
    then
      let n = List.foldl' (\v c -> v * 10 + Char.digitToInt c) 0 part in
      if n <= 255 then Just n else Nothing
    else Nothing


splitOn :: String -> String -> [String]
splitOn separator text =
  case List.stripPrefix separator text of
    Just rest ->
      "" : splitOn separator rest

    Nothing ->
      case text of
        [] ->
          [""]

        c : rest ->
          case splitOn separator rest of
            first : others -> (c : first) : others
            [] -> [[c]]


-- | A Host as the text of an answer: printable ASCII as it is, any other character as ?, at most 200 characters
shown :: String -> String
shown host =
  let
    safe c = if c >= ' ' && c <= '~' then c else '?'
  in
  map safe (take 200 host) ++ (if length host > 200 then "..." else "")
