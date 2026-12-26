/* fmn_cell.h -- Firmiana T5-rules4: the mutable cell of the self-hosted compiler (Firmiana.Mono.Cell; Kernel.IORef of firmiana-tools/t5).
 * Emitted after fmn_lazy.h only by a program that calls the kernel. The cell is a fmn_lazy; this is the one write that a holder can
 * observe, so Kernel.IORef calls it inside a step of a Task only. One thread, as the rest of fmn_lazy.h. */
#ifndef FMN_CELL_H
#define FMN_CELL_H

/* borrows the cell, consumes the value (a word of the closure ABI; `isref`: it is a reference). The old value is dropped last: its
   release may run through anything, also through this cell. The result is 1, so that the call cannot be left out as unused */
static FMN_UNUSED uint32_t fmn_cell_overwrite(fmn_ref c, fmn_word v, int isref) {
  fmn_lazy *z = (fmn_lazy *)c;
  fmn_ref old = z->h.nptr ? z->slot.p : NULL;
  if (z->state == FMN_LAZY_FORCING) fmn_lazy_crash();
  z->slot = v; z->h.nptr = isref ? 1 : 0; z->state = FMN_LAZY_VALUE;
  if (old != NULL) FMN_RC_DROP(old);
  return 1u;
}

#endif
