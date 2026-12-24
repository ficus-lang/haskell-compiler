/* fic_mt_dropall.h -- DROPALL-MT: the registry of FIC_DROP_ALL (fic_rt.h: one open addressing table of the live objects) in an MT
 * program. Not a header of its own: fic_rt.h includes it after fic_reg_del when FIC_MT is defined; only a FIC_DROP_ALL build reads it.
 * Every thread registers the objects it allocates and frees, so the table is changed under a short lock. Without it an entry was lost
 * (two threads in one slot, or a table being grown), and the free of that object stopped as a double free that never was.
 * The macros take every use below (fic_mt_alloc.h, fic_mt_free.h, fic_vector_regrow). The order at each use is what makes the lock enough:
 * an object leaves the registry before its memory is given back and enters it after it was handed out, so an address has one holder.
 * fic_reg_has and the walk of fic_shutdown need no lock: they run when the workers have been joined (FIC_MT_JOIN_ALL, fic_mt_stop.h). */
static char fic_mt_reg_lock;
static void fic_mt_reg_add(void *o) { FIC_MT_LOCK(fic_mt_reg_lock); fic_reg_add(o); FIC_MT_UNLOCK(fic_mt_reg_lock); }
static void fic_mt_reg_del(void *o) { FIC_MT_LOCK(fic_mt_reg_lock); fic_reg_del(o); FIC_MT_UNLOCK(fic_mt_reg_lock); }
#define fic_reg_add(o) fic_mt_reg_add(o)
#define fic_reg_del(o) fic_mt_reg_del(o)
