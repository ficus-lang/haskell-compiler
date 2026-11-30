{-# OPTIONS_GHC -Wall #-}
{-# LANGUAGE TemplateHaskell #-}
module Ficus.Mono.WebMisc
  ( webKernels
  , urlRuntime
  , bodyUsesUrl
  , bodyUsesEndian
  , patchSched
  , bodyUsesZone
  , patchZone
  )
  where


-- Ficus WEB-misc (docs/WEB-KERNELS-AUDIT.md section 2): the small kernels of elm/url and elm/bytes that the C run time lacked.
--
-- * `Url.percentEncode` and `Url.percentDecode` (`Elm.Kernel.Url.*`, ids `elm/url:Url.<name>` through Kernel.directKernelIds) are
--   runtime/fic_url.h, emitted only by a program whose C calls `fic_url_`.
-- * `Bytes.getHostEndianness` is redirected to overlay/FicOverlayBytes.elm (Ficus.Mono.Overlay), which maps the kernel
--   `FicOverlayBytes.hostEndianness` (0 = LE, 1 = BE). In Elm it is a binding whose callback succeeds at once, so the process waits in
--   the run queue behind the others; here it is the binding kind FIC_BIND_ENDIAN, which `patchSched` adds to runtime/fic_sched.h only
--   in programs that call `fic_task_endian`, so the C of every other program is unchanged.
-- * `Time.getZoneName` (decision of WEB-misc, docs/WEB-KERNELS-AUDIT.md section 5): the IANA name, unchanged. `patchZone` replaces
--   fic_zone_name of runtime/fic_sched.h in programs that call `fic_task_zone`: TZ without a leading ':' (a path loses its prefix up
--   to `zoneinfo/`), else the target of the link /etc/localtime after `zoneinfo/`, else "UTC"; "Etc/UTC" is "UTC" as under node.


import qualified Data.List as List

import Ficus.Mono.Embed (embedFiles)


-- | (callee id, arity, ownership signature) of the kernels
webKernels :: [(String, Int, String)]
webKernels =
  [ ("elm/url:Url.percentEncode", 1, "b"), ("elm/url:Url.percentDecode", 1, "b")
  , ("author/project:FicOverlayBytes.hostEndianness", 1, "s")
  ]


urlRuntime :: String
urlRuntime =
  $(embedFiles [ "runtime/fic_url.h" ])


bodyUsesUrl :: String -> Bool
bodyUsesUrl body = "fic_url_" `List.isInfixOf` body


bodyUsesEndian :: String -> Bool
bodyUsesEndian body = "fic_task_endian" `List.isInfixOf` body


-- | fic_sched.h with the binding of `Bytes.getHostEndianness`
patchSched :: String -> Either String String
patchSched text =
  do  t1 <- replaceOnce
              "       FIC_BIND_HERE, FIC_BIND_ZONE };\n"
              "       FIC_BIND_HERE, FIC_BIND_ZONE, FIC_BIND_ENDIAN };\n"
              text
      t2 <- replaceOnce
              "  case FIC_BIND_NOW: case FIC_BIND_HERE: case FIC_BIND_ZONE:\n"
              (concat
                [ "  case FIC_BIND_ENDIAN: {                         /* WEB-misc: Bytes.getHostEndianness, 0 = LE, 1 = BE */\n"
                , "    uint32_t one = 1;\n"
                , "    fic_sched_resume(p, fic_task_succeed(fic_w_i(*(unsigned char *)&one == 1 ? 0 : 1), 0));\n"
                , "    break; }\n"
                , "  case FIC_BIND_NOW: case FIC_BIND_HERE: case FIC_BIND_ZONE:\n"
                ])
              t1
      t3 <- replaceOnce
              "static FIC_UNUSED fic_ref fic_task_zone(void) {"
              "static FIC_UNUSED fic_ref fic_task_endian(void) { return fic_task_bind_new(FIC_BIND_ENDIAN, FIC_W_UNIT, FIC_W_UNIT, 0, 0); }\nstatic FIC_UNUSED fic_ref fic_task_zone(void) {"
              t2
      return ("/* WEB-misc: fic_sched.h with the binding of Bytes.getHostEndianness (Ficus.Mono.WebMisc.patchSched) */\n" ++ t3)


replaceOnce :: String -> String -> String -> Either String String
replaceOnce old new text =
  case breakOn old text of
    Just (before, after) -> Right (before ++ new ++ drop (length old) after)
    Nothing -> Left ("WebMisc.patchSched: the runtime text has changed (" ++ takeWhile (/= '\n') old ++ ")")
  where
    breakOn pat s = go [] s
      where
        go acc rest
          | pat `List.isPrefixOf` rest = Just (reverse acc, rest)
          | otherwise = case rest of { c : cs -> go (c : acc) cs; [] -> Nothing }


bodyUsesZone :: String -> Bool
bodyUsesZone body = "fic_task_zone()" `List.isInfixOf` body


-- | fic_sched.h with the zone name of WEB-misc (the old function is kept under another name, unused)
patchZone :: String -> Either String String
patchZone text =
  do  t1 <- replaceOnce "static fic_ref fic_zone_name(void) {" "static FIC_UNUSED fic_ref fic_zone_name_e2(void) {" text
      t2 <- replaceOnce "/* Random.generate (step 6)" (zoneName ++ "/* Random.generate (step 6)") t1
      return t2
  where
    zoneName = concat
      [ "/* WEB-misc (Ficus.Mono.WebMisc.patchZone): the IANA name of the zone, unchanged (node gives ICU's names for renamed zones) */\n"
      , "static fic_ref fic_zone_name_of(const char *z) {\n"
      , "  const char *p = strstr(z, \"zoneinfo/\");\n"
      , "  if (p != NULL) z = p + 9;\n"
      , "  if (strcmp(z, \"Etc/UTC\") == 0) z = \"UTC\";\n"
      , "  return fic_str_new(z, (int64_t)strlen(z));\n"
      , "}\n"
      , "static fic_ref fic_zone_name(void) {\n"
      , "  const char *tz = getenv(\"TZ\");\n"
      , "  if (tz != NULL && *tz == ':') tz++;\n"
      , "  if (tz != NULL && *tz != 0 && strchr(tz, ',') == NULL) return fic_zone_name_of(tz);\n"
      , "#if defined(__unix__) || defined(__APPLE__)\n"
      , "  {\n"
      , "    char buf[256];\n"
      , "    ssize_t n = readlink(\"/etc/localtime\", buf, sizeof buf - 1);\n"
      , "    if (n > 0) { buf[n] = 0; if (strstr(buf, \"zoneinfo/\") != NULL) return fic_zone_name_of(buf); }\n"
      , "  }\n"
      , "#endif\n"
      , "  return fic_zone_name_of(\"UTC\");\n"
      , "}\n\n"
      ]
