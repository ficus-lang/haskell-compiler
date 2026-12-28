/* dropview.c -- REV-4 (docs/notes/STR-4-REVIEW.md, finding 2): the object check of FMN_DROP_ALL (fmn_check_object, fmn_rt.h) still wants the
   text of a view to lie at `bytes` of its parent. A text that grew in place has room, so its view is called bad. The check only looks at
   objects that are live at the end (leaks), so a sound program never sees it: a leaked view is reported twice, once wrongly.
   Repaired in INTEG-39: the line below must say `gone`.
     exit 0 and `open`: the view of a text with room is called bad; exit 0 and `gone`: it is not. Built with -DFMN_RC -DFMN_DROP_ALL. */
#define FMN_COUNT_OBJECTS 1
#include <stdio.h>
#include "fmn_rt.h"
#include "fmn_pool.h"
#include "fmn_base.h"
#include "fmn_string.h"
#include "fmn_num.h"
#include "fmn_format.h"
#include "fmn_closure.h"
#include "fmn_case.h"
#include "fmn_strview.h"
#include "fmn_ustring.h"
#include "fmn_strgrow.h"

int main(void) {
  fmn_string *a = fmn_str_alloc(400);
  fmn_ref x = fmn_str_new("0123456789", 10), s, v;
  size_t plain, room;
  memset(a->data, 'a', 400); a->units = 400;
  v = fmn_sv_suffix(&a->h, 10, 390);
  plain = fmn_check_object(v);                       /* a view of a text without room: sound */
  fmn_drop(v);
  s = fmn_str_append_l(&a->h, x);                    /* the text grows in place: it has room now */
  v = fmn_sv_suffix(s, 10, 400);
  room = fmn_check_object(v) + fmn_check_object(s);
  fmn_drop(v); fmn_drop(s); fmn_drop(x);
  printf("%s: a view of a text %s room is called %s\n", plain == 0 && room != 0 ? "open" : plain == 0 ? "gone" : "FAIL", "with", room ? "bad" : "sound");
  return plain != 0;
}
