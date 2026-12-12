/*
 * NetPoke point-B hook: one byte to netpoke_noded per hold/release, wait for its one-byte answer.
 *   'H' -> 'K' once the bottleneck queue on the node is closed;  'R' -> 'K' once this pod's hold is gone.
 * Any other answer, a timeout or a broken connection prints "nodehold: FAILED ..." (the run is then INVALID, Amendment 3
 * decision 2) and the pause continues with the pod hold (point A) only. A broken connection is re-tried at the next pause.
 * Every successful toggle prints one line with its round-trip time and CLOCK_MONOTONIC seconds, like net_hold.c does.
 */
#include "node_hold.h"

#include <errno.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/time.h>
#include <sys/un.h>
#include <time.h>
#include <unistd.h>

static int enabled = 0;
static int fd = -1;
static int held = 0;
static char path[sizeof(((struct sockaddr_un *)0)->sun_path)];
static unsigned long n_ok_hold = 0, n_fail = 0;

static long long now_ns(void)
{
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (long long)ts.tv_sec * 1000000000LL + ts.tv_nsec;
}

static int connect_helper(void)
{
    struct sockaddr_un a;
    struct timeval to = { .tv_sec = 0, .tv_usec = 100000 };   /* a hung helper must not hang the pause thread */

    fd = socket(AF_UNIX, SOCK_STREAM | SOCK_CLOEXEC, 0);
    if (fd < 0) {
        return -1;
    }
    setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &to, sizeof(to));
    setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &to, sizeof(to));
    memset(&a, 0, sizeof(a));
    a.sun_family = AF_UNIX;
    memcpy(a.sun_path, path, sizeof(a.sun_path) - 1);
    if (connect(fd, (struct sockaddr *)&a, sizeof(a)) != 0) {
        int e = errno;
        close(fd);
        fd = -1;
        errno = e;
        return -1;
    }
    return 0;
}

/* one request/answer; returns the answer byte, or 0 with errno set */
static char ask(char m)
{
    char r = 0;
    if (fd < 0 && connect_helper() != 0) {
        return 0;
    }
    if (send(fd, &m, 1, MSG_NOSIGNAL) != 1 || recv(fd, &r, 1, 0) != 1) {
        int e = errno ? errno : EPIPE;
        close(fd);
        fd = -1;
        errno = e;
        return 0;
    }
    return r;
}

int node_hold_init_from_env(void)
{
    const char *p = getenv("SLOWPOKE_NODE_HOLD_SOCK");
    if (p == NULL || *p == '\0') {
        return 0;                                  /* hook off: nothing else happens anywhere */
    }
    if (strlen(p) >= sizeof(path)) {
        fprintf(stderr, "nodehold: FAILED socket path too long: %s\n", p);
        return -1;
    }
    strcpy(path, p);
    enabled = 1;
    if (connect_helper() != 0) {
        fprintf(stderr, "nodehold: FAILED connect %s at start (%s); will retry at every pause\n", path, strerror(errno));
        return -1;
    }
    fprintf(stderr, "nodehold: connected to %s\n", path);
    return 0;
}

void node_hold(void)
{
    if (!enabled) {
        return;
    }
    long long t0 = now_ns();
    errno = 0;
    char r = ask('H');
    long long t1 = now_ns();
    if (r == 'K') {
        held = 1;
        n_ok_hold++;
        fprintf(stderr, "nodehold: hold n=%lu took_ns=%lld uptime_s=%.6f\n", n_ok_hold, t1 - t0, t1 / 1e9);
    } else {
        n_fail++;
        fprintf(stderr, "nodehold: FAILED hold answer=%c (%s) took_ns=%lld uptime_s=%.6f fails=%lu\n",
                r ? r : '-', r ? "helper refused" : strerror(errno), t1 - t0, t1 / 1e9, n_fail);
    }
}

void node_release(void)
{
    if (!enabled || !held) {
        return;
    }
    held = 0;
    long long t0 = now_ns();
    errno = 0;
    char r = ask('R');
    long long t1 = now_ns();
    if (r == 'K') {
        fprintf(stderr, "nodehold: release took_ns=%lld uptime_s=%.6f\n", t1 - t0, t0 / 1e9);
    } else {
        n_fail++;
        fprintf(stderr, "nodehold: FAILED release answer=%c (%s) took_ns=%lld uptime_s=%.6f fails=%lu\n",
                r ? r : '-', r ? "helper refused" : strerror(errno), t1 - t0, t0 / 1e9, n_fail);
    }
}
