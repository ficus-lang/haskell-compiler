/* PERF-t5a: stack samples of a program without perf or ptrace.  LD_PRELOAD=sample.so SAMPLE_OUT=file CMD: a CPU-time timer
 * interrupts the program and the handler writes the call stack (backtrace, which unwinds by .eh_frame) to the file.  A record
 * is a count and that many addresses, innermost first; the first record holds one address, where the program is loaded.
 * firmiana-tests/t5/stacksample.py names the addresses.  Linux, glibc.
 * SAMPLE_INSTRUCTIONS=N (T5-store): a sample every N user instructions instead, so a busy machine does not change the shares.  A Firmiana program runs in the
 * first thread that it makes (fmn_rt.h, the large stack), so that thread is the one counted. */
#define _GNU_SOURCE
#include <dlfcn.h>
#include <execinfo.h>
#include <fcntl.h>
#include <linux/perf_event.h>
#include <link.h>
#include <pthread.h>
#include <signal.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/syscall.h>
#include <sys/time.h>
#include <unistd.h>

#define DEPTH 30000

static int out = -1;
static int counter = -1; /* the instruction counter: it stops at each signal, so the handler is not counted */
static void *frames[DEPTH + 1];

static void take(int sig)
{
    (void)sig;
    int n = backtrace(frames + 1, DEPTH);
    if (n > 2) {
        /* frames[1] is this function, frames[2] the signal trampoline */
        frames[2] = (void *)(uintptr_t)(n - 2);
        if (write(out, frames + 2, (size_t)(n - 1) * sizeof(void *)) < 0) { out = -1; }
    }
    if (counter >= 0) ioctl(counter, PERF_EVENT_IOC_REFRESH, 1);
}

/* a SIGPROF to this thread at every n-th user instruction; 0 if the kernel refuses */
static int count_instructions(uint64_t n)
{
    struct perf_event_attr at;
    memset(&at, 0, sizeof at);
    at.size = sizeof at;
    at.type = PERF_TYPE_HARDWARE;
    at.config = PERF_COUNT_HW_INSTRUCTIONS;
    at.sample_period = n;
    at.exclude_kernel = 1;
    at.exclude_hv = 1;
    at.disabled = 1;
    int fd = (int)syscall(SYS_perf_event_open, &at, 0, -1, -1, PERF_FLAG_FD_CLOEXEC);
    if (fd < 0) return 0;
    struct f_owner_ex owner = { F_OWNER_TID, (pid_t)syscall(SYS_gettid) };
    counter = fd;
    return fcntl(fd, F_SETFL, O_ASYNC) == 0 && fcntl(fd, F_SETSIG, SIGPROF) == 0 && fcntl(fd, F_SETOWN_EX, &owner) == 0
        && ioctl(fd, PERF_EVENT_IOC_REFRESH, 1) == 0;
}

static uint64_t period;
static void *(*first_run)(void *);

static void *first_thread(void *arg)
{
    if (!count_instructions(period)) _exit(97);
    return first_run(arg);
}

int pthread_create(pthread_t *thread, const pthread_attr_t *attr, void *(*run)(void *), void *arg)
{
    static int (*real)(pthread_t *, const pthread_attr_t *, void *(*)(void *), void *);
    if (!real) real = (int (*)(pthread_t *, const pthread_attr_t *, void *(*)(void *), void *))dlsym(RTLD_NEXT, "pthread_create");
    if (period && !first_run) {
        first_run = run;
        return real(thread, attr, first_thread, arg);
    }
    return real(thread, attr, run, arg);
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
    const char *n = getenv("SAMPLE_INSTRUCTIONS");
    if (n) {
        period = strtoull(n, 0, 10);
        return;
    }
    struct itimerval it = { { 0, 4000 }, { 0, 4000 } };
    setitimer(ITIMER_PROF, &it, 0);
}
