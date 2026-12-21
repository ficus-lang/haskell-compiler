#include <stdio.h>
#include <math.h>
#include <stdint.h>

/* POST44-FIX: a crash of the program (Debug.todo, a forced lazy value, `==` on functions, a too deep Json value, a mailbox misuse) ends it with
   live objects by design. Under AddressSanitizer the leak check at the end (LeakSanitizer asks this function) is left out after such a crash;
   the crash text and the exit code are unchanged. Other builds: nothing. */
#if defined(__SANITIZE_ADDRESS__)
#  define FIC_ASAN_BUILD 1
#elif defined(__has_feature)
#  if __has_feature(address_sanitizer)
#    define FIC_ASAN_BUILD 1
#  endif
#endif
#ifdef FIC_ASAN_BUILD
static volatile int fic_crashing;
int __lsan_is_turned_off(void);
int __lsan_is_turned_off(void) { return fic_crashing; }
#  define FIC_CRASHING() (fic_crashing = 1)
#else
#  define FIC_CRASHING() ((void)0)
#endif

#define FIC_UNREACHABLE() abort()         /* a case of Elm is exhaustive */

#define FIC_SUB64(a, b) ((int64_t)((uint64_t)(a) - (uint64_t)(b)))
#define FIC_NEG64(a) ((int64_t)(0u - (uint64_t)(a)))


/* the number of UTF-16 units of n bytes of UTF-8 (STR-2): one for each byte that is not a continuation byte, and one more for the first
   byte of a four byte character (a character above U+FFFF is two units, as in JavaScript). Every character that is not ASCII has fewer
   units than bytes, so units == n says that the text is ASCII. Eight bytes at a time: a 1 in the byte of `less` for a continuation
   byte (bit 7 without bit 6), in the byte of `more` for a first byte of four (bits 7 to 4); at most 255 words before the sums are read */
static int64_t fic_str_units_of(const char *p, int64_t n) {
  const uint64_t ones = UINT64_C(0x0101010101010101), low = UINT64_C(0x00FF00FF00FF00FF), sum = UINT64_C(0x0001000100010001);
  int64_t i = 0, c = n & ~(int64_t)7;
  while (n - i >= 8) {
    uint64_t less = 0, more = 0, w;
    int64_t end = n - i > 255 * 8 ? i + 255 * 8 : n - 7;
    for (; i < end; i += 8) {
      memcpy(&w, p + i, 8);
      less += ((w & ~(w << 1)) >> 7) & ones;
      more += ((w & (w << 1) & (w << 2) & (w << 3)) >> 7) & ones;
    }
    c -= (int64_t)((((less & low) + ((less >> 8) & low)) * sum) >> 48);
    c += (int64_t)((((more & low) + ((more >> 8) & low)) * sum) >> 48);
  }
  for (; i < n; i++) c += (((unsigned char)p[i] & 0xC0u) != 0x80u) + ((unsigned char)p[i] >= 0xF0u);
  return c;
}
