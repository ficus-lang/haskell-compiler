/* fic_list.h -- RT-PERF2 4: List.reverse that reuses the cells it is given. Emitted only by programs that call it (the kernel
   `elm/core:List.reverse`, signature "o": the list is consumed; Ficus.Mono.Kernel, Ficus.Mono.CGen.Expr). The prelude (fic_rt.h) comes first.

   The cells are walked from the front while each one has one owner (fic_is_unique: the count is 1, and in an MT program the cell is local to
   its domain): its tail pointer is turned to point back and the cell joins the result, so nothing is allocated and nothing is freed. At the
   first cell that has another owner the rest is copied, as `foldl (::) []` does: a new cell for each of the remaining cells, with the elements
   counted again and the result so far as the tail. Only the one count of that shared cell which this call holds is given up; the cells
   behind it belong to its other owners and are not touched. A list that the caller still uses after the call has been dup'd by the caller
   (the Rc pass), so its cells are shared and are copied: the result is the one of the reverse before, with the same counts.

   A cell is { header; reference fields; scalar fields } (Ficus.Mono.Layout): the tail is the last reference field, whatever the class of
   the elements (the head's own reference leaves come before it). The call gives the size of a cell and its number of references (the
   class of the elements is a part of the key of the kernel): a static cell (a list literal made at compile time) has no size class of
   its own. The empty list is a cell of tag 0, a cons has tag 1. */

/* without -DFIC_RC no count is kept (every count stays 1): nothing is ever unique, the list is always copied, as before */
#ifdef FIC_RC
#  define FIC_LIST_UNIQUE(l) fic_is_unique(l)
#else
#  define FIC_LIST_UNIQUE(l) 0
#endif

static fic_ref fic_list_reverse(fic_ref l, size_t bytes, unsigned nptr) {
  fic_ref acc = fic_nil();
  while (l->tag == 1u) {
    fic_ref *tail = (fic_ref *)(void *)(l + 1) + (nptr - 1);
    if (FIC_LIST_UNIQUE(l)) {
      fic_ref next = *tail;                      /* the cell's count of the tail becomes ours */
      *tail = acc;
      acc = l;
      l = next;
    } else {                                     /* shared from here on: copy the rest, then give up our count of this cell */
      fic_ref c = l;
      while (c->tag == 1u) {
        const fic_ref *src = (const fic_ref *)(const void *)(c + 1);
        fic_ref n = (fic_ref)fic_alloc(bytes, 1u, nptr);
        fic_ref *dst = (fic_ref *)(void *)(n + 1);
        unsigned k;
        memcpy(dst, src, bytes - sizeof(fic_hdr));
        for (k = 0; k + 1 < nptr; k++) FIC_RC_DUP(src[k]);
        dst[nptr - 1] = acc;
        acc = n;
        c = src[nptr - 1];
      }
      FIC_RC_DROP(l);
      return acc;
    }
  }
  FIC_RC_DROP(l);
  return acc;
}
