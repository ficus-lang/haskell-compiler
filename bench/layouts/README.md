# Layouts: is a small change of the timing real?

Two builds of one program differ by up to 9% in cycles from code placement alone, at equal instructions
(ALIGN-1, 25 Dec 2026). So a change of a few percent is judged over several layouts of each build.

    python3 bench/layouts/build.py -o DIR rbtree:old=old.c rbtree:new=new.c
    python3 bench/layouts/bench.py DIR bench/layouts/cases.json old new --only rbtree

- `build.py` compiles the C of `ficus make --output=x.c` to assembly with the flags of `ficus make`, and builds 6
  layouts (`-k`): the first as compiled, the others with 0 to 63 random bytes after each function. The gaps depend
  only on the program's name and the layout's number. `--cc` and `--flags NAME=FLAGS` (both repeatable) add a
  build for each compiler and flag set; their names are then part of the variant (`old.clang.f64`).
- `bench.py` runs all builds of a case in random order, 3 rounds, with `perf stat` (user cycles). Per layout it
  keeps the least of the rounds, then prints the median over the layouts, the difference to the first variant's
  median, the spread (largest / smallest - 1) and the instructions. It stops if an output differs; times such
  as `12 ms` in the output are ignored.
- A case in `cases.json`: `program`, and optionally `args`, `workers` (`FIC_WORKERS`; one worker runs on core
  `--cpu`, more on one thread of each core), `input` (text) or `stdin` (file next to the json), `env`.

A difference below the spread is not settled by 6 layouts: rbtree, AL-1c against AL-1b, gave +4.8% with 6 and
-1.3% with 24 (`-k 24`, about a minute). Compare builds that differ only in the change: check the instructions
first, and the base commits of the two compilers. Timings beside other jobs
are noisier with several workers. Only gcc and clang on x86-64 Linux; compile and time under the memory cap.
