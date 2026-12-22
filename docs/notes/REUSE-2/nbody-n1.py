import sys
# nbody-n1.py in.c out.c : hand edit of against and move: the element is read through a pointer, only the changed fields are stored
t = open(sys.argv[1]).read()
def rep(a, b, cnt=1):
    global t
    assert t.count(a) == cnt, (a, t.count(a)); t = t.replace(a, b)
# against
rep("      fic_s_ddddddd vg253 = FIC_VECTOR_GET(v_bodies, fic_s_ddddddd, v_j);\n      fic_s_ddddddd v_b = vg253;\n",
    "      fic_s_ddddddd *pb253 = &FIC_VECTOR_AT(v_bodies, fic_s_ddddddd, v_j);\n#define v_b (*pb253)\n")
rep("      fic_s_ddddddd v__up73 = v_b;\n      double a284 = (v__up73).f0;\n      double a285 = (v__up73).f1;\n      double a286 = (v__up73).f2;\n", "")
rep("      double a296 = (v__up73).f6;\n      fic_s_ddddddd a297 = (fic_s_ddddddd){ a284, a285, a286, a289, a292, a295, a296 };\n      fic_s_ddddddd vx298 = a297;\n      fic_ref upd299 = v_bodies;\n      if (FIC_VECTOR_IN_RANGE(FIC_CHECK_UNIQUE(upd299), v_j)) { FIC_VECTOR_AT(upd299, fic_s_ddddddd, v_j) = vx298; FIC_STAT(fic_n_inplace++); }\n      else upd299 = fic_vector_set(v_j, &vx298, upd299, \"Main.against\");\n",
    "      fic_ref upd299 = v_bodies;\n      if (FIC_VECTOR_IN_RANGE(FIC_CHECK_UNIQUE(upd299), v_j)) { pb253->f3 = a289; pb253->f4 = a292; pb253->f5 = a295; }\n      else { fic_s_ddddddd vx298 = (fic_s_ddddddd){ v_b.f0, v_b.f1, v_b.f2, a289, a292, a295, v_b.f6 }; upd299 = fic_vector_set(v_j, &vx298, upd299, \"Main.against\"); }\n#undef v_b\n")
# move
rep("      fic_s_ddddddd vg229 = FIC_VECTOR_GET(v_bodies, fic_s_ddddddd, v_i);\n      fic_s_ddddddd v_b = vg229;\n",
    "      fic_s_ddddddd *pb229 = &FIC_VECTOR_AT(v_bodies, fic_s_ddddddd, v_i);\n#define v_b (*pb229)\n")
rep("      fic_s_ddddddd v__up64 = v_b;\n", "")
rep("      double a243 = (v__up64).f3;\n      double a244 = (v__up64).f4;\n      double a245 = (v__up64).f5;\n      double a246 = (v__up64).f6;\n      fic_s_ddddddd a247 = (fic_s_ddddddd){ a234, a238, a242, a243, a244, a245, a246 };\n      fic_s_ddddddd vx248 = a247;\n      fic_ref upd249 = v_bodies;\n      if (FIC_VECTOR_IN_RANGE(FIC_CHECK_UNIQUE(upd249), v_i)) { FIC_VECTOR_AT(upd249, fic_s_ddddddd, v_i) = vx248; FIC_STAT(fic_n_inplace++); }\n      else upd249 = fic_vector_set(v_i, &vx248, upd249, \"Main.move\");\n",
    "      fic_ref upd249 = v_bodies;\n      if (FIC_VECTOR_IN_RANGE(FIC_CHECK_UNIQUE(upd249), v_i)) { pb229->f0 = a234; pb229->f1 = a238; pb229->f2 = a242; }\n      else { fic_s_ddddddd vx248 = (fic_s_ddddddd){ a234, a238, a242, v_b.f3, v_b.f4, v_b.f5, v_b.f6 }; upd249 = fic_vector_set(v_i, &vx248, upd249, \"Main.move\"); }\n#undef v_b\n")
open(sys.argv[2], "w").write(t)
