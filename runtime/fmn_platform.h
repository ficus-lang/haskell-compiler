/* Firmiana effects (docs/EFFECTS-CHECK.md, slice E1): the platform objects that exist before the scheduler (E2, fmn_sched.h).
 *
 * Cmd and Sub are one structure (Elm's Platform.js): a leaf (manager home, value), a batch (a list of bags) or a map (tagger, bag).
 * They are counted heap objects with the header convention (references first, nptr counts them). E1 only needs the empty batch:
 * `Cmd.none` and `Sub.none` (`batch []` in Elm) are one static immortal object, handed out as an owned reference (like the
 * primitive decoders of fmn_json.h): a dup on the way out, so a drop by the receiver keeps the count at FMN_IMMORTAL. */
#ifndef FMN_PLATFORM_H
#define FMN_PLATFORM_H

#define FMN_TAG_BAG_NONE    0xFFD0u   /* the empty batch: no fields */

static fmn_hdr fmn_bag_none = { FMN_IMMORTAL, FMN_TAG_BAG_NONE, 0, 0 };

static FMN_UNUSED fmn_ref fmn_bag_none_ref(void) { fmn_ref r = &fmn_bag_none; FMN_RC_DUP(r); return r; }

/* E1 step 3, FMN_STATS: the counters of the runtime (fmn_rt.h, fmn_jsarray.h, fmn_vector.h) between the entry and the exit of the typed
 * stepper (fmn_app_step, generated): what the program's `update` and `subscriptions` did to the model. "copies" = copied + vec_copy:
 * an array or vector that was updated while shared. The D-fx-3 contract (G17): 0 for a model that nothing else holds. */
#ifdef FMN_STATS
static size_t fmn_model_steps, fmn_model_inplace, fmn_model_copied, fmn_model_vcopy, fmn_model_reuse_miss;
static size_t fmn_model_at[4];
static FMN_UNUSED void fmn_model_enter(void) {
  fmn_model_at[0] = fmn_n_inplace; fmn_model_at[1] = fmn_n_copied; fmn_model_at[2] = fmn_n_vcopy; fmn_model_at[3] = fmn_n_reuse_miss;
}
static FMN_UNUSED void fmn_model_leave(void) {
  fmn_model_steps++;
  fmn_model_inplace += fmn_n_inplace - fmn_model_at[0]; fmn_model_copied += fmn_n_copied - fmn_model_at[1];
  fmn_model_vcopy += fmn_n_vcopy - fmn_model_at[2]; fmn_model_reuse_miss += fmn_n_reuse_miss - fmn_model_at[3];
}
static FMN_UNUSED void fmn_model_report(void) {
  fprintf(stderr, "FMN_STATS model: steps %zu inplace %zu copied %zu vec_copy %zu reuse_miss %zu model_copies %zu\n",
          fmn_model_steps, fmn_model_inplace, fmn_model_copied, fmn_model_vcopy, fmn_model_reuse_miss, fmn_model_copied + fmn_model_vcopy);
}
#endif

#endif
