/* fic_cell.h -- Ficus T5-rules4: the mutable cell of the self-hosted compiler (Ficus.Mono.Cell; Kernel.IORef of ficus-tools/t5).
 * Emitted after fic_lazy.h only by a program that calls the kernel. The cell is a fic_lazy; this is the one write that a holder can
 * observe, so Kernel.IORef calls it inside a step of a Task only. One thread, as the rest of fic_lazy.h. */
#ifndef FIC_CELL_H
#define FIC_CELL_H

/* borrows the cell, consumes the value (a word of the closure ABI; `isref`: it is a reference). The old value is dropped last: its
   release may run through anything, also through this cell. The result is 1, so that the call cannot be left out as unused */
static FIC_UNUSED uint32_t fic_cell_overwrite(fic_ref c, fic_word v, int isref) {
  fic_lazy *z = (fic_lazy *)c;
  fic_ref old = z->h.nptr ? z->slot.p : NULL;
  if (z->state == FIC_LAZY_FORCING) fic_lazy_crash();
  z->slot = v; z->h.nptr = isref ? 1 : 0; z->state = FIC_LAZY_VALUE;
  if (old != NULL) FIC_RC_DROP(old);
  return 1u;
}

#endif
