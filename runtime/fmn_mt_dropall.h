/* fmn_mt_dropall.h -- DROPALL-MT: the registry of FMN_DROP_ALL (fmn_rt.h: one open addressing table of the live objects) in an MT
 * program. Not a header of its own: fmn_rt.h includes it after fmn_reg_del when FMN_MT is defined; only a FMN_DROP_ALL build reads it.
 * Every thread registers the objects it allocates and frees, so the table is changed under a short lock. Without it an entry was lost
 * (two threads in one slot, or a table being grown), and the free of that object stopped as a double free that never was.
 * The macros take every use below (fmn_mt_alloc.h, fmn_mt_free.h, fmn_vector_regrow). The order at each use is what makes the lock enough:
 * an object leaves the registry before its memory is given back and enters it after it was handed out, so an address has one holder.
 * fmn_reg_has and the walk of fmn_shutdown need no lock: they run when the workers have been joined (FMN_MT_JOIN_ALL, fmn_mt_stop.h). */
static char fmn_mt_reg_lock;
static void fmn_mt_reg_add(void *o) { FMN_MT_LOCK(fmn_mt_reg_lock); fmn_reg_add(o); FMN_MT_UNLOCK(fmn_mt_reg_lock); }
static void fmn_mt_reg_del(void *o) { FMN_MT_LOCK(fmn_mt_reg_lock); fmn_reg_del(o); FMN_MT_UNLOCK(fmn_mt_reg_lock); }
#define fmn_reg_add(o) fmn_mt_reg_add(o)
#define fmn_reg_del(o) fmn_mt_reg_del(o)
