// Временная диагностика CI: кто и как завершает процесс тестов UI.
#include <execinfo.h>
#include <fcntl.h>
#include <pthread.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

static int logfd = -1;

static void dump(const char *why) {
    dprintf(logfd, "== %s pid=%d fd0=%x fd1=%x fd2=%x\n", why, getpid(),
            fcntl(0, F_GETFL), fcntl(1, F_GETFL), fcntl(2, F_GETFL));
    void *frames[96];
    int n = backtrace(frames, 96);
    backtrace_symbols_fd(frames, n, logfd);
}

static void on_exit_handler(void) { dump("atexit"); }

static void on_signal(int sig) {
    char why[32];
    snprintf(why, sizeof why, "signal %d", sig);
    dump(why);
    signal(sig, SIG_DFL);
    raise(sig);
}

static void *watch(void *arg) {
    int last1 = fcntl(1, F_GETFL), last2 = fcntl(2, F_GETFL);
    dprintf(logfd, "watch start fd1=%x fd2=%x\n", last1, last2);
    for (;;) {
        usleep(20000);
        int f1 = fcntl(1, F_GETFL), f2 = fcntl(2, F_GETFL);
        if (f1 != last1 || f2 != last2) {
            dprintf(logfd, "fd flags changed fd1 %x->%x fd2 %x->%x\n", last1, f1, last2, f2);
            last1 = f1; last2 = f2;
        }
    }
    return NULL;
}

__attribute__((constructor)) static void init(void) {
    if (strstr(getprogname(), "swiftpm-testing-helper") == NULL) return;
    char path[256];
    snprintf(path, sizeof path, "/tmp/exitlog-%d.log", getpid());
    logfd = open(path, O_WRONLY | O_CREAT | O_TRUNC, 0644);
    dprintf(logfd, "start pid=%d\n", getpid());
    atexit(on_exit_handler);
    int sigs[] = {SIGTERM, SIGHUP, SIGINT, SIGQUIT, SIGUSR1, SIGUSR2, SIGPIPE, SIGXFSZ};
    for (unsigned i = 0; i < sizeof sigs / sizeof *sigs; i++) signal(sigs[i], on_signal);
    pthread_t t;
    pthread_create(&t, NULL, watch, NULL);
}
