/* Compiler.Firmiana.Timings (FIRMIANA_TIMINGS=1): the rows of wall time per pass. The compiler calls these from one thread.
   Every function but t5_timing_now answers 0. */
/* as t5_io.c: with -std=c99 wasi-libc hides clock_gettime */
#if !defined(_WIN32) && !defined(__APPLE__)
#define _GNU_SOURCE
#endif
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

#define T5_ROWS 128

static struct { char name[64]; int64_t us, n; } t5_rows[T5_ROWS];
static int t5_nrows;
static int64_t t5_mark, t5_first;
static int64_t t5_stack[32];      /* the start times of the running `timed` calls */
static int t5_depth;

static int64_t t5_us(void) {
    struct timespec t;
    clock_gettime(CLOCK_MONOTONIC, &t);
    return (int64_t)t.tv_sec * 1000000 + t.tv_nsec / 1000;
}

static void t5_row(const char *name, size_t n, int64_t us) {
    int i;
    if (n > sizeof t5_rows[0].name - 1) n = sizeof t5_rows[0].name - 1;
    for (i = 0; i < t5_nrows; i++)
        if (strlen(t5_rows[i].name) == n && memcmp(t5_rows[i].name, name, n) == 0) break;
    if (i == t5_nrows) {
        if (t5_nrows == T5_ROWS) return;
        memcpy(t5_rows[i].name, name, n);
        t5_rows[i].name[n] = 0;
        t5_nrows++;
    }
    t5_rows[i].us += us;
    t5_rows[i].n++;
}

int64_t t5_timing_now(const char *name, size_t n) {
    (void)name; (void)n;
    return t5_us();
}

int64_t t5_timing_add(const char *name, size_t n, int64_t from) {
    t5_row(name, n, t5_us() - from);
    return 0;
}

int64_t t5_timing_push(const char *name, size_t n) {
    (void)name; (void)n;
    if (t5_depth < 32) t5_stack[t5_depth] = t5_us();
    t5_depth++;
    return 0;
}

int64_t t5_timing_pop(const char *name, size_t n) {
    t5_depth--;
    if (t5_depth < 32) t5_row(name, n, t5_us() - t5_stack[t5_depth]);
    return 0;
}

int64_t t5_timing_start(const char *name, size_t n) {
    (void)name; (void)n;
    t5_mark = t5_us();
    if (!t5_first) t5_first = t5_mark;
    return 0;
}

int64_t t5_timing_lap(const char *name, size_t n) {
    int64_t now = t5_us();
    t5_row(name, n, now - t5_mark);
    t5_mark = t5_us();
    return 0;
}

int64_t t5_timing_report(const char *name, size_t n) {
    int i;
    (void)name; (void)n;
    for (i = 0; i < t5_nrows; i++)
        fprintf(stderr, "FIRMIANA_TIMINGS: wall_ms=%.1f alloc_mb=- n=%lld %s\n", t5_rows[i].us / 1000.0, (long long)t5_rows[i].n, t5_rows[i].name);
    if (t5_first) fprintf(stderr, "FIRMIANA_TIMINGS: wall_ms=%.1f alloc_mb=- n=1 total\n", (t5_us() - t5_first) / 1000.0);
    return 0;
}
