/* PERF-t5a: stack samples of a program without perf or ptrace.  LD_PRELOAD=sample.so SAMPLE_OUT=file CMD: a CPU-time timer
 * interrupts the program and the handler writes the call stack (backtrace, which unwinds by .eh_frame) to the file.  A record
 * is a count and that many addresses, innermost first; the first record holds one address, where the program is loaded.
 * ficus-tests/t5/stacksample.py names the addresses.  Linux, glibc. */
#define _GNU_SOURCE
#include <execinfo.h>
#include <fcntl.h>
#include <link.h>
#include <signal.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include <sys/time.h>
#include <unistd.h>

#define DEPTH 30000

static int out = -1;
static void *frames[DEPTH + 1];

static void take(int sig)
{
    (void)sig;
    int n = backtrace(frames + 1, DEPTH);
    if (n <= 2) return;
    /* frames[1] is this function, frames[2] the signal trampoline */
    frames[2] = (void *)(uintptr_t)(n - 2);
    if (write(out, frames + 2, (size_t)(n - 1) * sizeof(void *)) < 0) { out = -1; }
}

static int base(struct dl_phdr_info *info, size_t size, void *to)
{
    (void)size;
    *(uintptr_t *)to = info->dlpi_addr;
    return 1; /* the first object is the program */
}

__attribute__((constructor)) static void start(void)
{
    const char *path = getenv("SAMPLE_OUT");
    if (!path) return;
    unsetenv("LD_PRELOAD"); /* a child (the C compiler) is not sampled */
    out = open(path, O_WRONLY | O_CREAT | O_APPEND, 0644);
    if (out < 0) return;
    uintptr_t head[2] = { 1, 0 };
    dl_iterate_phdr(base, &head[1]);
    if (write(out, head, sizeof head) < 0) return;
    void *warm[4];
    backtrace(warm, 4); /* loads the unwinder outside the handler */
    struct sigaction sa;
    memset(&sa, 0, sizeof sa);
    sa.sa_handler = take;
    sa.sa_flags = SA_RESTART;
    sigaction(SIGPROF, &sa, 0);
    struct itimerval it = { { 0, 4000 }, { 0, 4000 } };
    setitimer(ITIMER_PROF, &it, 0);
}
