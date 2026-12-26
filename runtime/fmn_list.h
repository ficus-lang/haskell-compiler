/* fmn_list.h -- RT-PERF2 4: List.reverse that reuses the cells it is given. Emitted only by programs that call it (the kernel
   `elm/core:List.reverse`, signature "o": the list is consumed; Firmiana.Mono.Kernel, Firmiana.Mono.CGen.Expr). The prelude (fmn_rt.h) comes first.

   The cells are walked from the front while each one has one owner (fmn_is_unique: the count is 1, and in an MT program the cell is local to
   its domain): its tail pointer is turned to point back and the cell joins the result, so nothing is allocated and nothing is freed. At the
   first cell that has another owner the rest is copied, as `foldl (::) []` does: a new cell for each of the remaining cells, with the elements
   counted again and the result so far as the tail. Only the one count of that shared cell which this call holds is given up; the cells
   behind it belong to its other owners and are not touched. A list that the caller still uses after the call has been dup'd by the caller
   (the Rc pass), so its cells are shared and are copied: the result is the one of the reverse before, with the same counts.

   A cell is { header; reference fields; scalar fields } (Firmiana.Mono.Layout): the tail is the last reference field, whatever the class of
   the elements (the head's own reference leaves come before it). The call gives the size of a cell and its number of references (the
   class of the elements is a part of the key of the kernel): a static cell (a list literal made at compile time) has no size class of
   its own. The empty list is a cell of tag 0, a cons has tag 1. */

/* without -DFMN_RC no count is kept (every count stays 1): nothing is ever unique, the list is always copied, as before */
#ifdef FMN_RC
#  define FMN_LIST_UNIQUE(l) fmn_is_unique(l)
#else
#  define FMN_LIST_UNIQUE(l) 0
#endif

static fmn_ref fmn_list_reverse(fmn_ref l, size_t bytes, unsigned nptr) {
  fmn_ref acc = fmn_nil();
  while (l->tag == 1u) {
    fmn_ref *tail = (fmn_ref *)(void *)(l + 1) + (nptr - 1);
    if (FMN_LIST_UNIQUE(l)) {
      fmn_ref next = *tail;                      /* the cell's count of the tail becomes ours */
      *tail = acc;
      acc = l;
      l = next;
    } else {                                     /* shared from here on: copy the rest, then give up our count of this cell */
      fmn_ref c = l;
      while (c->tag == 1u) {
        const fmn_ref *src = (const fmn_ref *)(const void *)(c + 1);
        fmn_ref n = (fmn_ref)fmn_alloc(bytes, 1u, nptr);
        fmn_ref *dst = (fmn_ref *)(void *)(n + 1);
        unsigned k;
        memcpy(dst, src, bytes - sizeof(fmn_hdr));
        for (k = 0; k + 1 < nptr; k++) FMN_RC_DUP(src[k]);
        dst[nptr - 1] = acc;
        acc = n;
        c = src[nptr - 1];
      }
      FMN_RC_DROP(l);
      return acc;
    }
  }
  FMN_RC_DROP(l);
  return acc;
}
