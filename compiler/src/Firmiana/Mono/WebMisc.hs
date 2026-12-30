{-# OPTIONS_GHC -Wall #-}
{-# LANGUAGE TemplateHaskell #-}
module Firmiana.Mono.WebMisc
  ( webKernels
  , urlRuntime
  , bodyUsesUrl
  , bodyUsesEndian
  , patchSched
  , bodyUsesZone
  , patchZone
  )
  where


-- Firmiana WEB-misc (docs/WEB-KERNELS-AUDIT.md section 2): the small kernels of elm/url and elm/bytes that the C run time lacked.
--
-- * `Url.percentEncode` and `Url.percentDecode` (`Elm.Kernel.Url.*`, ids `elm/url:Url.<name>` through Kernel.directKernelIds) are
--   runtime/fmn_url.h, emitted only by a program whose C calls `fmn_url_`.
-- * `Bytes.getHostEndianness` is redirected to overlay/FmnOverlayBytes.elm (Firmiana.Mono.Overlay), which maps the kernel
--   `FmnOverlayBytes.hostEndianness` (0 = LE, 1 = BE). In Elm it is a binding whose callback succeeds at once, so the process waits in
--   the run queue behind the others; here it is the binding kind FMN_BIND_ENDIAN, which `patchSched` adds to runtime/fmn_sched.h only
--   in programs that call `fmn_task_endian`, so the C of every other program is unchanged.
-- * `Time.here`, `Time.getZoneName` (docs/WEB-KERNELS-AUDIT.md section 5): `patchZone` replaces the zone functions of
--   runtime/fmn_sched.h in programs that call one of them: the IANA name on native C, the host's zone on the WASM reactor.


import qualified Data.List as List

import Firmiana.Mono.Embed (embedFiles)
import Data.List.Utils (breakOn)


-- | (callee id, arity, ownership signature) of the kernels
webKernels :: [(String, Int, String)]
webKernels =
  [ ("elm/url:Url.percentEncode", 1, "b"), ("elm/url:Url.percentDecode", 1, "b")
  , ("author/project:FmnOverlayBytes.hostEndianness", 1, "s")
  ]


urlRuntime :: String
urlRuntime =
  $(embedFiles [ "runtime/fmn_url.h" ])


bodyUsesUrl :: String -> Bool
bodyUsesUrl body = "fmn_url_" `List.isInfixOf` body


bodyUsesEndian :: String -> Bool
bodyUsesEndian body = "fmn_task_endian" `List.isInfixOf` body


-- | fmn_sched.h with the binding of `Bytes.getHostEndianness`
patchSched :: String -> Either String String
patchSched text =
  do  t1 <- replaceOnce
              "       FMN_BIND_HERE, FMN_BIND_ZONE };\n"
              "       FMN_BIND_HERE, FMN_BIND_ZONE, FMN_BIND_ENDIAN };\n"
              text
      t2 <- replaceOnce
              "  case FMN_BIND_NOW: case FMN_BIND_HERE: case FMN_BIND_ZONE:\n"
              (concat
                [ "  case FMN_BIND_ENDIAN: {                         /* WEB-misc: Bytes.getHostEndianness, 0 = LE, 1 = BE */\n"
                , "    uint32_t one = 1;\n"
                , "    fmn_sched_resume(p, fmn_task_succeed(fmn_w_i(*(unsigned char *)&one == 1 ? 0 : 1), 0));\n"
                , "    break; }\n"
                , "  case FMN_BIND_NOW: case FMN_BIND_HERE: case FMN_BIND_ZONE:\n"
                ])
              t1
      t3 <- replaceOnce
              "static FMN_UNUSED fmn_ref fmn_task_zone(void) {"
              "static FMN_UNUSED fmn_ref fmn_task_endian(void) { return fmn_task_bind_new(FMN_BIND_ENDIAN, FMN_W_UNIT, FMN_W_UNIT, 0, 0); }\nstatic FMN_UNUSED fmn_ref fmn_task_zone(void) {"
              t2
      return ("/* WEB-misc: fmn_sched.h with the binding of Bytes.getHostEndianness (Firmiana.Mono.WebMisc.patchSched) */\n" ++ t3)


-- | R2 #6: the anchor must occur exactly once (as the other patchers require), else the failure becomes `#error`
replaceOnce :: String -> String -> String -> Either String String
replaceOnce old new text =
  case breakOn old text of
    Just (before, after)
      | breakOn old after == Nothing -> Right (before ++ new ++ after)
      | otherwise -> Left ("WebMisc.patchSched: the runtime text has the anchor more than once (" ++ takeWhile (/= '\n') old ++ ")")
    Nothing -> Left ("WebMisc.patchSched: the runtime text has changed (" ++ takeWhile (/= '\n') old ++ ")")


bodyUsesZone :: String -> Bool
bodyUsesZone body = any (`List.isInfixOf` body) ["fmn_task_zone()", "fmn_task_here()"]


-- | fmn_sched.h with the zone functions of WEB-misc, in programs that call Time.here or Time.getZoneName (the old functions are kept
-- under other names: the offset is still the native one).
--
-- * native C: the offset as before; the name is the IANA name, unchanged (TZ without a leading ':', a path after `zoneinfo/`, else
--   the target of /etc/localtime after `zoneinfo/`, else "UTC"; "Etc/UTC" is "UTC" as under node). Windows (WIN-C): the name of
--   Windows' own ICU in place of the link, and the offset of a zone named by TZ from ICU too (runtime/fmn_win_zone.h).
-- * the WASM reactor (FMN_WASM_REACTOR, runtime/fmn_wasm_reactor.c): both come from the host import `firmiana.host_zone` of the shim
--   (runtime/fmn_wasm_shim.js): the offset is -getTimezoneOffset() now and the name Intl's timeZone, as Elm's kernels read them; a
--   host without a name (-1) gives "", which overlay/FmnOverlayTime.elm turns into `Offset` as Elm's catch does.
patchZone :: String -> Either String String
patchZone text =
  do  t1 <- replaceOnce "static int64_t fmn_zone_offset(void) {" "static FMN_UNUSED int64_t fmn_zone_offset_e2(void) {" text
      t2 <- replaceOnce "static fmn_ref fmn_zone_name(void) {" "static FMN_UNUSED fmn_ref fmn_zone_name_e2(void) {" t1
      replaceOnce "/* Random.generate (step 6)" (zoneText ++ "/* Random.generate (step 6)") t2
  where
    zoneText = $(embedFiles [ "runtime/fmn_win_zone.h" ]) ++ unlines
      [ "/* WEB-misc (Firmiana.Mono.WebMisc.patchZone): the zone of Time.here and Time.getZoneName. Native: the offset as before and the"
      , "   IANA name unchanged (node gives ICU's names for renamed zones). WASM reactor: both from the host (fmn_wasm_shim.js host_zone). */"
      , "#ifdef FMN_WASM_REACTOR"
      , "__attribute__((import_module(\"firmiana\"), import_name(\"host_zone\"))) int fmn_host_zone(int32_t *offset, char *buf, int cap);"
      , "static int64_t fmn_zone_offset(void) {"
      , "  int32_t off = 0;"
      , "  char buf[1];"
      , "  (void)fmn_host_zone(&off, buf, 0);"
      , "  return (int64_t)off;"
      , "}"
      , "static fmn_ref fmn_zone_name(void) {"
      , "  int32_t off = 0;"
      , "  char buf[256];"
      , "  int n = fmn_host_zone(&off, buf, (int)sizeof buf);"
      , "  fmn_ref r;"
      , "  char *big;"
      , "  if (n < 0) return fmn_str_new(\"\", 0);                    /* no name: Offset (overlay/FmnOverlayTime.elm) */"
      , "  if (n <= (int)sizeof buf) return fmn_str_new(buf, (int64_t)n);"
      , "  big = (char *)malloc((size_t)n);"
      , "  if (big == NULL) fmn_oom();"
      , "  n = fmn_host_zone(&off, big, n);"
      , "  r = fmn_str_new(big, (int64_t)(n < 0 ? 0 : n));"
      , "  free(big);"
      , "  return r;"
      , "}"
      , "#else"
      , "static int64_t fmn_zone_offset(void) {"
      , "#ifdef _WIN32"
      , "  const char *tz = getenv(\"TZ\");"
      , "  int64_t m;"
      , "  if (tz != NULL && *tz == ':') tz++;"
      , "  if (tz != NULL && fmn_win_zone_at(tz, fmn_time_now_ms(), &m)) return m;"
      , "#endif"
      , "  return fmn_zone_offset_e2();"
      , "}"
      , "static fmn_ref fmn_zone_name_of(const char *z) {"
      , "  const char *p = strstr(z, \"zoneinfo/\");"
      , "  if (p != NULL) z = p + 9;"
      , "  if (strcmp(z, \"Etc/UTC\") == 0) z = \"UTC\";"
      , "  return fmn_str_new(z, (int64_t)strlen(z));"
      , "}"
      , "static fmn_ref fmn_zone_name(void) {"
      , "  const char *tz = getenv(\"TZ\");"
      , "  if (tz != NULL && *tz == ':') tz++;"
      , "  if (tz != NULL && *tz != 0 && strchr(tz, ',') == NULL) return fmn_zone_name_of(tz);"
      , "#if defined(__unix__) || defined(__APPLE__)"
      , "  {"
      , "    char buf[256];"
      , "    ssize_t n = readlink(\"/etc/localtime\", buf, sizeof buf - 1);"
      , "    if (n > 0) { buf[n] = 0; if (strstr(buf, \"zoneinfo/\") != NULL) return fmn_zone_name_of(buf); }"
      , "  }"
      , "#elif defined(_WIN32)"
      , "  { char buf[400]; if (fmn_win_zone_name(buf, (int)sizeof buf)) return fmn_zone_name_of(buf); }"
      , "#endif"
      , "  return fmn_zone_name_of(\"UTC\");"
      , "}"
      , "#endif"
      , ""
      ]
