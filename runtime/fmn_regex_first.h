/* fmn_regex_first.h -- RT-PERF2 5: the bytes a match of a compiled program can start with. Emitted after fmn_regex.h (which declares the function and
   calls it when it compiles a pattern, and searches with the table it makes). The search then skips the positions where no match can start,
   instead of running the matcher at every one: `agggtaaa|tttaccct` is tried only where the text has an `a` or a `t`.

   The table is made by walking the program from its first instruction over the instructions that consume no character (jumps, both ways
   of a split, saves, anchors and word boundaries taken as true, the loop instructions both ways), and at each character instruction adding
   the bytes that can start a character it accepts: the ASCII bytes it accepts, by the test the matcher itself makes, and (all bytes of
   0x80 and above together) when it can accept a non-ASCII character. That set is never too small: an assertion, a count or an empty
   iteration can only make fewer starts possible. The walk gives up, and the search tries every position as before, when
     - the end of the program can be reached without a character (the pattern matches the empty string, where that string is), and
     - on a lookahead or a lookbehind (the character before and after the position matter), and on any instruction it does not know.
   Case folding (the i flag) is in the tests it calls: the byte of the other case is in the table. */

/* does a non-ASCII character match this character instruction (forward)? */
static int fmn_re_first_high(const int32_t *a) {
  switch (a[0] & 0xFF) {
  case FMN_RE_CHAR: return a[1] >= 0x80;           /* a character below 0x80 is not the case folding of one above, nor equal to it */
  case FMN_RE_ANY: return 1;
  default: {
    int32_t i;
    if (a[1]) return 1;                            /* a negated class takes the characters it does not name */
    for (i = 0; i < a[2]; i++) if ((uint32_t)a[3 + 2 * i + 1] >= 0x80u) return 1;
    return 0; }
  }
}

/* the table of the program code[0 .. nc): 1 and tab[256] filled, or 0: every position must be tried */
static int fmn_re_first_set(const int32_t *code, int32_t nc, int ci, unsigned char *tab) {
  unsigned char *seen = (unsigned char *)calloc((size_t)nc + 1, 1);
  int32_t *stk = (int32_t *)malloc(((size_t)nc + 1) * sizeof(int32_t));
  int32_t sp = 0, pc, b;
  int ok = 1, high = 0;
  if (seen == NULL || stk == NULL) fmn_oom();
  memset(tab, 0, 256);
#define FMN_RE_FIRST_GO(t) do { int32_t t_ = (t); if (t_ < 0 || t_ >= nc) { ok = 0; } else if (!seen[t_]) { seen[t_] = 1; stk[sp++] = t_; } } while (0)
  FMN_RE_FIRST_GO(0);
  while (ok && sp > 0) {
    const int32_t *a;
    pc = stk[--sp];
    a = code + pc;
    if (a[0] & FMN_RE_BACK) { ok = 0; break; }
    switch (a[0] & 0xFF) {
    case FMN_RE_MATCH: ok = 0; break;
    case FMN_RE_CHAR: case FMN_RE_ANY: case FMN_RE_CLASS:
      for (b = 0; b < 0x80; b++) if (fmn_re_ascii_test(ci, a, (uint32_t)b)) tab[b] = 1;
      if (fmn_re_first_high(a)) high = 1;
      break;
    case FMN_RE_JMP: FMN_RE_FIRST_GO(a[1]); break;
    case FMN_RE_SPLIT: FMN_RE_FIRST_GO(a[1]); FMN_RE_FIRST_GO(a[2]); break;
    case FMN_RE_SAVE: case FMN_RE_BACKREF: case FMN_RE_MARK: FMN_RE_FIRST_GO(pc + 2); break;      /* a back reference at the start: no group has text yet */
    case FMN_RE_BOL: case FMN_RE_EOL: case FMN_RE_WORDB: case FMN_RE_NWORDB: FMN_RE_FIRST_GO(pc + 1); break;
    case FMN_RE_RESETCAPS: case FMN_RE_SETREG: FMN_RE_FIRST_GO(pc + 3); break;
    case FMN_RE_LOOP: FMN_RE_FIRST_GO(pc + 6); FMN_RE_FIRST_GO(a[5]); break;
    case FMN_RE_ENDITER: FMN_RE_FIRST_GO(a[4]); break;
    case FMN_RE_REPEAT1: {                         /* min max greedy atom */
      const int32_t *atom = a + 4;
      if (a[2] != 0) {
        for (b = 0; b < 0x80; b++) if (fmn_re_ascii_test(ci, atom, (uint32_t)b)) tab[b] = 1;
        if (fmn_re_first_high(atom)) high = 1;
      }
      if (a[1] == 0 || a[2] == 0) FMN_RE_FIRST_GO(pc + 4 + fmn_re_atom_len(atom));
      break; }
    default: ok = 0; break;                        /* a lookahead or lookbehind, or an instruction this walk does not know */
    }
  }
#undef FMN_RE_FIRST_GO
  free(seen); free(stk);
  if (!ok) return 0;
  if (high) for (b = 0x80; b < 0x100; b++) tab[b] = 1;
  return 1;
}
