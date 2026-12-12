/*
 * netpoke_noded - NetPoke point-B hold helper (Amendment 3, step P1).
 *
 * Runs as root on a NODE (not in a pod). It holds the bottleneck queue that the cap script built under one htb class
 * (default 1:10) while a paused service is stopped, so backlog already waiting at the bottleneck cannot leave during a pause.
 *
 *   netpoke_noded --dev IF --mode plug|tbfgate [--parent 1:10] [--sock /run/netpoke/noded.sock] [--log FILE] [--max-hold-ms 2000]
 *
 * It never builds or deletes qdiscs. The cap script builds the leaf in EVERY arm (decision 1 of the P1 design):
 *   mode plug    : htb 1:10 -> plug   (byte FIFO, left open with release_indefinite)       hold = TCQ_PLUG_BUFFER, open = TCQ_PLUG_RELEASE_INDEFINITE
 *   mode tbfgate : htb 1:10 -> tbf    (gate, open = the parameters found at start-up) -> declared queue (fq_codel)
 *                  hold = same tbf with rate 8 kbit/s and burst 1600 B (tbf refills its bucket on every change, so at most one
 *                  packet of <= 1600 B leaves per hold), open = the exact TCA_TBF_PARMS read from the kernel at start-up.
 * Start-up refuses to run if the qdisc under --parent is not the kind the mode needs.
 *
 * Protocol (unix stream socket, one byte each way):  client 'H' -> reply 'K' once B is closed (or already closed by another client)
 *                                                     client 'R' -> reply 'K' once this client's hold is gone (B opens when no client holds)
 *                                                     reply 'F' = the netlink toggle failed; 'X' = release without a hold (e.g. after an
 *                                                     auto-release). Anything but 'K' is a failure: the run is invalid (decision 2).
 * B is closed while AT LEAST ONE client holds it (decision 4: several paused services on one node; hotel benchmark).
 * Safety: a client's hold is released automatically after --max-hold-ms (default 2000 ms) or when the client disconnects;
 *         on SIGTERM/SIGINT/SIGHUP or a fatal error the leaf is put back open with its start-up parameters (SIGKILL cannot be caught).
 * Every event is logged with CLOCK_MONOTONIC seconds (uptime_s), the same clock Poker prints in its pause markers.
 */
#define _GNU_SOURCE
#include <errno.h>
#include <fcntl.h>
#include <linux/netlink.h>
#include <linux/pkt_sched.h>
#include <linux/rtnetlink.h>
#include <net/if.h>
#include <poll.h>
#include <signal.h>
#include <stdarg.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/time.h>
#include <sys/un.h>
#include <time.h>
#include <unistd.h>

#define MAX_CLIENTS 64
#define CLOSED_RATE_BYTES 1000U   /* 8 kbit/s */
#define CLOSED_BURST_BYTES 1600U

enum mode { MODE_PLUG, MODE_TBF };

static enum mode mode;
static const char *dev, *sock_path = "/run/netpoke/noded.sock", *log_path;
static uint32_t parent = TC_H_MAKE(1U << 16, 0x10);
static long long max_hold_ns = 2000LL * 1000000LL;
static int ifindex, nl = -1, lsock = -1;
static unsigned int seq = 1;
static FILE *logf;
static volatile sig_atomic_t stop_sig;

static uint32_t leaf_handle;               /* handle of the qdisc under --parent */
static unsigned char tbf_open_parms[sizeof(struct tc_tbf_qopt)];
static int tbf_have_rate64; static uint64_t tbf_rate64;
static int b_closed;                       /* 1 while B is closed */
static long long b_closed_at;
static unsigned long n_close, n_open, n_hold, n_release, n_auto, n_disc, n_fail;

struct client { int fd; int id; int holding; long long hold_at; };
static struct client cl[MAX_CLIENTS];
static int next_id = 1;

static long long mono_ns(void) { struct timespec t; clock_gettime(CLOCK_MONOTONIC, &t); return t.tv_sec * 1000000000LL + t.tv_nsec; }

static void logm(const char *fmt, ...)
{
    va_list ap; FILE *f = logf ? logf : stderr;
    fprintf(f, "noded: uptime_s=%.6f ", mono_ns() / 1e9);
    va_start(ap, fmt); vfprintf(f, fmt, ap); va_end(ap);
    fputc('\n', f); fflush(f);
}

/* ---------- netlink ---------- */
static struct rtattr *tail(struct nlmsghdr *n) { return (struct rtattr *)((char *)n + NLMSG_ALIGN(n->nlmsg_len)); }
static int addattr(struct nlmsghdr *n, size_t max, int type, const void *d, int len)
{
    int l = RTA_LENGTH(len); struct rtattr *a;
    if (NLMSG_ALIGN(n->nlmsg_len) + RTA_ALIGN(l) > max) return -1;
    a = tail(n); a->rta_type = type; a->rta_len = l;
    if (len) memcpy(RTA_DATA(a), d, len);
    n->nlmsg_len = NLMSG_ALIGN(n->nlmsg_len) + RTA_ALIGN(l); return 0;
}

/* send one request and wait for the ACK carrying our sequence number; 0 or -1 with errno */
static int nl_talk(struct nlmsghdr *n)
{
    struct sockaddr_nl k = { .nl_family = AF_NETLINK };
    char buf[16384]; unsigned int myseq = n->nlmsg_seq;
    if (sendto(nl, n, n->nlmsg_len, 0, (struct sockaddr *)&k, sizeof(k)) < 0) return -1;
    for (;;) {
        ssize_t len = recv(nl, buf, sizeof(buf), 0);
        if (len < 0) { if (errno == EINTR) continue; return -1; }
        for (struct nlmsghdr *h = (struct nlmsghdr *)buf; NLMSG_OK(h, (unsigned int)len); h = NLMSG_NEXT(h, len)) {
            if (h->nlmsg_seq != myseq) continue;            /* stale reply of an earlier timed-out request */
            if (h->nlmsg_type == NLMSG_ERROR) {
                struct nlmsgerr *e = NLMSG_DATA(h);
                if (e->error) { errno = -e->error; return -1; }
                return 0;
            }
        }
    }
}

/* RTM_NEWQDISC without CREATE/REPLACE flags = 'tc qdisc change' on the existing leaf */
static int change_leaf(const char *kind, const void *opt, int optlen, int nested_tbf, const void *parms, int with_burst, uint32_t burst,
                       int with_rate64, uint64_t rate64)
{
    struct { struct nlmsghdr n; struct tcmsg t; char buf[512]; } r;
    memset(&r, 0, sizeof(r));
    r.n.nlmsg_len = NLMSG_LENGTH(sizeof(struct tcmsg)); r.n.nlmsg_type = RTM_NEWQDISC;
    r.n.nlmsg_flags = NLM_F_REQUEST | NLM_F_ACK; r.n.nlmsg_seq = seq++;
    r.t.tcm_family = AF_UNSPEC; r.t.tcm_ifindex = ifindex; r.t.tcm_parent = parent; r.t.tcm_handle = leaf_handle;
    if (addattr(&r.n, sizeof(r), TCA_KIND, kind, strlen(kind) + 1)) return -1;
    if (!nested_tbf) {
        if (addattr(&r.n, sizeof(r), TCA_OPTIONS, opt, optlen)) return -1;
    } else {
        struct rtattr *o = tail(&r.n);
        if (addattr(&r.n, sizeof(r), TCA_OPTIONS, NULL, 0)) return -1;
        if (addattr(&r.n, sizeof(r), TCA_TBF_PARMS, parms, sizeof(struct tc_tbf_qopt))) return -1;
        if (with_rate64 && addattr(&r.n, sizeof(r), TCA_TBF_RATE64, &rate64, sizeof(rate64))) return -1;
        if (with_burst && addattr(&r.n, sizeof(r), TCA_TBF_BURST, &burst, sizeof(burst))) return -1;
        o->rta_len = (char *)tail(&r.n) - (char *)o;
    }
    return nl_talk(&r.n);
}

static int plug_action(int action)
{
    struct tc_plug_qopt q; memset(&q, 0, sizeof(q)); q.action = action;
    return change_leaf("plug", &q, sizeof(q), 0, NULL, 0, 0, 0, 0);
}

static int b_set(int close_it)
{
    if (mode == MODE_PLUG) return plug_action(close_it ? TCQ_PLUG_BUFFER : TCQ_PLUG_RELEASE_INDEFINITE);
    if (!close_it) return change_leaf("tbf", NULL, 0, 1, tbf_open_parms, 0, 0, tbf_have_rate64, tbf_rate64);
    struct tc_tbf_qopt q; memcpy(&q, tbf_open_parms, sizeof(q));
    q.rate.rate = CLOSED_RATE_BYTES;
    return change_leaf("tbf", NULL, 0, 1, &q, 1, CLOSED_BURST_BYTES, 0, 0);
}

/* find the qdisc whose parent is --parent; remember its handle (and the tbf open parameters) */
static int discover(void)
{
    struct { struct nlmsghdr n; struct tcmsg t; } r;
    struct sockaddr_nl k = { .nl_family = AF_NETLINK };
    char buf[32768]; int found = 0, done = 0; char kind[32] = "";
    memset(&r, 0, sizeof(r));
    r.n.nlmsg_len = NLMSG_LENGTH(sizeof(struct tcmsg)); r.n.nlmsg_type = RTM_GETQDISC;
    r.n.nlmsg_flags = NLM_F_REQUEST | NLM_F_DUMP; r.n.nlmsg_seq = seq++;
    r.t.tcm_family = AF_UNSPEC; r.t.tcm_ifindex = ifindex;
    if (sendto(nl, &r, r.n.nlmsg_len, 0, (struct sockaddr *)&k, sizeof(k)) < 0) return -1;
    while (!done) {
        ssize_t len = recv(nl, buf, sizeof(buf), 0);
        if (len < 0) { if (errno == EINTR) continue; return -1; }
        for (struct nlmsghdr *h = (struct nlmsghdr *)buf; NLMSG_OK(h, (unsigned int)len); h = NLMSG_NEXT(h, len)) {
            if (h->nlmsg_type == NLMSG_DONE) { done = 1; break; }
            if (h->nlmsg_type == NLMSG_ERROR) { errno = -((struct nlmsgerr *)NLMSG_DATA(h))->error; return -1; }
            if (h->nlmsg_type != RTM_NEWQDISC) continue;
            struct tcmsg *t = NLMSG_DATA(h);
            if (t->tcm_ifindex != ifindex || t->tcm_parent != parent) continue;
            int alen = h->nlmsg_len - NLMSG_LENGTH(sizeof(*t)); struct rtattr *a = (struct rtattr *)((char *)t + NLMSG_ALIGN(sizeof(*t)));
            found++; leaf_handle = t->tcm_handle;
            for (; RTA_OK(a, alen); a = RTA_NEXT(a, alen)) {
                if (a->rta_type == TCA_KIND) snprintf(kind, sizeof(kind), "%s", (char *)RTA_DATA(a));
                if (a->rta_type == TCA_OPTIONS) {
                    int olen = RTA_PAYLOAD(a);
                    for (struct rtattr *o = RTA_DATA(a); RTA_OK(o, olen); o = RTA_NEXT(o, olen)) {
                        if (o->rta_type == TCA_TBF_PARMS && RTA_PAYLOAD(o) >= sizeof(struct tc_tbf_qopt))
                            memcpy(tbf_open_parms, RTA_DATA(o), sizeof(struct tc_tbf_qopt));
                        if (o->rta_type == TCA_TBF_RATE64 && RTA_PAYLOAD(o) >= 8) { tbf_have_rate64 = 1; memcpy(&tbf_rate64, RTA_DATA(o), 8); }
                    }
                }
            }
        }
    }
    if (found != 1) { logm("FATAL found %d qdiscs under parent %x:%x on %s (need exactly 1; did the cap script build the leaf?)",
                           found, parent >> 16, parent & 0xffff, dev); return -1; }
    const char *need = mode == MODE_PLUG ? "plug" : "tbf";
    if (strcmp(kind, need)) { logm("FATAL leaf %x: under %x:%x is '%s', mode needs '%s'", leaf_handle >> 16, parent >> 16, parent & 0xffff, kind, need); return -1; }
    if (mode == MODE_TBF) {
        struct tc_tbf_qopt *q = (struct tc_tbf_qopt *)tbf_open_parms;
        if (!q->rate.rate && !tbf_have_rate64) { logm("FATAL tbf leaf without readable TCA_TBF_PARMS"); return -1; }
        logm("start dev=%s parent=%x:%x leaf=%x: kind=tbf open: rate_Bps=%u%s limit=%u buffer_ticks=%u mtu_ticks=%u",
             dev, parent >> 16, parent & 0xffff, leaf_handle >> 16, q->rate.rate, tbf_have_rate64 ? " (rate64 set)" : "",
             q->limit, q->buffer, q->mtu);
    } else {
        logm("start dev=%s parent=%x:%x leaf=%x: kind=plug (assumed open, as the cap script leaves it: release_indefinite)",
             dev, parent >> 16, parent & 0xffff, leaf_handle >> 16);
    }
    return 0;
}

/* ---------- hold bookkeeping ---------- */
static int n_holding(void) { int n = 0; for (int i = 0; i < MAX_CLIENTS; i++) n += cl[i].fd >= 0 && cl[i].holding; return n; }

/* make B match 'is any client holding'; returns 0 if B is in the wanted state */
static int sync_b(const char *why, int cid)
{
    int want = n_holding() > 0;
    if (want == b_closed) return 0;
    long long t0 = mono_ns(); int rc = b_set(want); long long t1 = mono_ns();
    if (rc) { n_fail++; logm("FAIL %s client=%d B %s: %s took_ns=%lld", why, cid, want ? "close" : "open", strerror(errno), t1 - t0); return -1; }
    if (want) { b_closed = 1; b_closed_at = t1; n_close++; }
    else { logm("B open client=%d why=%s closed_ms=%.3f took_ns=%lld", cid, why, (t1 - b_closed_at) / 1e6, t1 - t0); b_closed = 0; n_open++; }
    if (want) logm("B closed client=%d why=%s took_ns=%lld", cid, why, t1 - t0);
    return 0;
}

static void reply(struct client *c, char k) { (void)!send(c->fd, &k, 1, MSG_DONTWAIT | MSG_NOSIGNAL); }

static void drop_client(struct client *c, const char *why)
{
    if (c->holding) {
        c->holding = 0; n_disc++;
        logm("disconnect-release client=%d why=%s held_ms=%.3f", c->id, why, (mono_ns() - c->hold_at) / 1e6);
        sync_b("disconnect", c->id);
    } else logm("client %d gone (%s)", c->id, why);
    close(c->fd); c->fd = -1;
}

static void handle(struct client *c, char m)
{
    if (m == 'H') {
        if (c->holding) { logm("hold client=%d dup (already holding)", c->id); reply(c, 'K'); return; }
        c->holding = 1; c->hold_at = mono_ns(); n_hold++;
        if (sync_b("hold", c->id)) { c->holding = 0; reply(c, 'F'); return; }
        logm("hold client=%d n=%lu holders=%d", c->id, n_hold, n_holding());
        reply(c, 'K');
    } else if (m == 'R') {
        if (!c->holding) { logm("release client=%d WITHOUT hold (auto-released earlier?)", c->id); reply(c, 'X'); return; }
        c->holding = 0; n_release++;
        int rc = sync_b("release", c->id);
        logm("release client=%d n=%lu held_ms=%.3f holders=%d", c->id, n_release, (mono_ns() - c->hold_at) / 1e6, n_holding());
        reply(c, rc ? 'F' : 'K');
    } else logm("client %d sent unknown byte 0x%02x (ignored)", c->id, (unsigned char)m);
}

static void restore_and_exit(int code, const char *why)
{
    for (int i = 0; i < MAX_CLIENTS; i++) if (cl[i].fd >= 0) { cl[i].holding = 0; close(cl[i].fd); cl[i].fd = -1; }
    int rc = 0;
    if (nl >= 0 && leaf_handle) { rc = b_set(0); b_closed = 0; }   /* always write the open state, even if we think it is open */
    logm("exit why=%s restore_open=%s holds=%lu releases=%lu closes=%lu opens=%lu auto_releases=%lu disconnect_releases=%lu fails=%lu",
         why, rc ? strerror(errno) : "OK", n_hold, n_release, n_close, n_open, n_auto, n_disc, n_fail);
    if (lsock >= 0) { close(lsock); unlink(sock_path); }
    exit(rc ? 1 : code);
}

static void on_sig(int s) { stop_sig = s; }

static void usage(void)
{
    fprintf(stderr, "usage: netpoke_noded --dev IF --mode plug|tbfgate [--parent 1:10] [--sock PATH] [--log FILE] [--max-hold-ms 2000]\n");
    exit(2);
}

int main(int argc, char **argv)
{
    const char *m = NULL;
    for (int i = 1; i < argc; i++) {
        if (i + 1 >= argc) usage();
        if (!strcmp(argv[i], "--dev")) dev = argv[++i];
        else if (!strcmp(argv[i], "--mode")) m = argv[++i];
        else if (!strcmp(argv[i], "--sock")) sock_path = argv[++i];
        else if (!strcmp(argv[i], "--log")) log_path = argv[++i];
        else if (!strcmp(argv[i], "--max-hold-ms")) max_hold_ns = atoll(argv[++i]) * 1000000LL;
        else if (!strcmp(argv[i], "--parent")) {
            unsigned int maj, min;
            if (sscanf(argv[++i], "%x:%x", &maj, &min) != 2) usage();
            parent = TC_H_MAKE(maj << 16, min);
        } else usage();
    }
    if (!dev || !m) usage();
    if (!strcmp(m, "plug")) mode = MODE_PLUG; else if (!strcmp(m, "tbfgate")) mode = MODE_TBF; else usage();
    if (max_hold_ns <= 0) usage();
    if (log_path && !(logf = fopen(log_path, "a"))) { perror("log"); return 1; }
    for (int i = 0; i < MAX_CLIENTS; i++) cl[i].fd = -1;

    struct sigaction sa; memset(&sa, 0, sizeof(sa)); sa.sa_handler = on_sig;   /* no SA_RESTART: poll() returns EINTR */
    sigaction(SIGTERM, &sa, NULL); sigaction(SIGINT, &sa, NULL); sigaction(SIGHUP, &sa, NULL);
    signal(SIGPIPE, SIG_IGN);

    if (!(ifindex = if_nametoindex(dev))) { logm("FATAL unknown device %s", dev); return 1; }
    nl = socket(AF_NETLINK, SOCK_RAW | SOCK_CLOEXEC, NETLINK_ROUTE);
    struct sockaddr_nl me = { .nl_family = AF_NETLINK };
    if (nl < 0 || bind(nl, (struct sockaddr *)&me, sizeof(me))) { logm("FATAL netlink: %s", strerror(errno)); return 1; }
    if (discover()) { nl = -1; return 1; }
    struct timeval to = { 0, 100000 };          /* a kernel that never answers must not hang a pause forever */
    setsockopt(nl, SOL_SOCKET, SO_RCVTIMEO, &to, sizeof(to));

    /* socket: refuse if another helper answers on it; a stale file from a dead helper is replaced */
    struct sockaddr_un ua; memset(&ua, 0, sizeof(ua)); ua.sun_family = AF_UNIX;
    if (strlen(sock_path) >= sizeof(ua.sun_path)) { logm("FATAL socket path too long"); return 1; }
    strcpy(ua.sun_path, sock_path);
    { char d[sizeof(ua.sun_path)]; strcpy(d, sock_path); char *s = strrchr(d, '/'); if (s && s != d) { *s = 0; mkdir(d, 0755); } }
    int probe = socket(AF_UNIX, SOCK_STREAM | SOCK_CLOEXEC, 0);
    if (probe >= 0 && connect(probe, (struct sockaddr *)&ua, sizeof(ua)) == 0) { logm("FATAL another helper is already serving %s", sock_path); return 1; }
    if (probe >= 0) close(probe);
    unlink(sock_path);
    lsock = socket(AF_UNIX, SOCK_STREAM | SOCK_CLOEXEC, 0);
    if (lsock < 0 || bind(lsock, (struct sockaddr *)&ua, sizeof(ua)) || listen(lsock, 16)) { logm("FATAL socket %s: %s", sock_path, strerror(errno)); lsock = -1; restore_and_exit(1, "socket"); }
    chmod(sock_path, 0666);
    { struct timespec rt; clock_gettime(CLOCK_REALTIME, &rt);
      logm("ready sock=%s mode=%s max_hold_ms=%lld wallclock=%lld.%06ld pid=%d", sock_path, m, max_hold_ns / 1000000, (long long)rt.tv_sec, rt.tv_nsec / 1000, getpid()); }

    for (;;) {
        if (stop_sig) restore_and_exit(0, stop_sig == SIGTERM ? "SIGTERM" : stop_sig == SIGINT ? "SIGINT" : "SIGHUP");
        struct pollfd p[MAX_CLIENTS + 1]; int idx[MAX_CLIENTS + 1], np = 0;
        p[np].fd = lsock; p[np].events = POLLIN; idx[np++] = -1;
        long long now = mono_ns(), next = -1;
        for (int i = 0; i < MAX_CLIENTS; i++) if (cl[i].fd >= 0) {
            p[np].fd = cl[i].fd; p[np].events = POLLIN; idx[np++] = i;
            if (cl[i].holding) { long long d = cl[i].hold_at + max_hold_ns; if (next < 0 || d < next) next = d; }
        }
        int tmo = next < 0 ? 1000 : (int)((next - now) / 1000000 + 1); if (tmo < 0) tmo = 0;
        if (b_closed != (n_holding() > 0)) tmo = 10;                 /* an earlier toggle failed: retry soon (below) */
        int r = poll(p, np, tmo);
        if (r < 0 && errno != EINTR) restore_and_exit(1, "poll");
        now = mono_ns();
        for (int i = 0; i < MAX_CLIENTS; i++)                       /* auto-release */
            if (cl[i].fd >= 0 && cl[i].holding && now - cl[i].hold_at >= max_hold_ns) {
                cl[i].holding = 0; n_auto++;
                logm("auto-release client=%d held_ms=%.3f (limit %lld ms)", cl[i].id, (now - cl[i].hold_at) / 1e6, max_hold_ns / 1000000);
                sync_b("auto-release", cl[i].id);
            }
        if (b_closed != (n_holding() > 0)) sync_b("retry", 0);        /* never leave B closed with no holder (or open with one) */
        if (r <= 0) continue;
        if (p[0].revents & POLLIN) {
            int fd = accept4(lsock, NULL, NULL, SOCK_CLOEXEC);
            if (fd >= 0) {
                int i; for (i = 0; i < MAX_CLIENTS && cl[i].fd >= 0; i++);
                if (i == MAX_CLIENTS) { logm("too many clients, refusing one"); close(fd); }
                else { cl[i].fd = fd; cl[i].id = next_id++; cl[i].holding = 0; logm("client %d connected", cl[i].id); }
            }
        }
        for (int j = 1; j < np; j++) {
            struct client *c = &cl[idx[j]];
            if (c->fd < 0 || !(p[j].revents & (POLLIN | POLLHUP | POLLERR))) continue;
            char b[64]; ssize_t n = recv(c->fd, b, sizeof(b), MSG_DONTWAIT);
            if (n == 0) { drop_client(c, "eof"); continue; }
            if (n < 0) { if (errno != EAGAIN && errno != EINTR) drop_client(c, strerror(errno)); continue; }
            for (ssize_t k = 0; k < n && c->fd >= 0; k++) handle(c, b[k]);
        }
    }
}
