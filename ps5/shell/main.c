/* OpenMCM2 PS5 titles — the C shell, shared by every title (tools/build-title.sh compiles it with
 * -DTITLE_ID=… -DAPP_NAME=… -DLOG_NAME=… from the title's title.env).
 * SPDX-License-Identifier: GPL-3.0-or-later
 * Structure after RUFFLE5 ruffle-ps5-title/shell/main.c (PS5_RUFFLE_SHELL_V4, GPL-3.0-or-later).
 *
 * Does what must happen in the title executable itself, logging each step, then hands over to Rust:
 *   1. ps5_fp_ieee(): IEEE floating-point state (a title starts with FTZ/DAZ on).
 *   2. /data/openmcm2/LOG_NAME (the previous run kept as LOG_NAME.1) — every line also goes to the
 *      Mac over UDP once Rust has the socket.
 *   3. Crash handler: SIGSEGV/SIGBUS/SIGILL/SIGFPE/SIGABRT/SIGSYS write the signal, the faulting
 *      address, rip and the step that was running, to the log file and over UDP, with only
 *      async-signal-safe calls; then the default action.
 *   4. sceNetInit() (BSD sockets answer EACCES in a title until it ran), sceAgcInit(8) before any
 *      Vulkan, sceSystemServiceHideSplashScreen().
 *   5. RADV's ICD entry for Rust (mm2-ps5-sys gpu.rs), a toast, then the title's Rust entry
 *      mm2_title_main(data_dir, title_dir).
 */
#include <errno.h>
#include <fcntl.h>
#include <signal.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <ucontext.h>
#include <unistd.h>

#include <ps5platform/context.h>
#include <ps5platform/heap.h>
#include <ps5platform/kernel.h>

void ps5_fp_ieee(void);
int32_t sceAgcInit(uint32_t version);
int sceSystemServiceHideSplashScreen(void);
int sceNetInit(void);
int sceSystemServiceLoadExec(const char *path, char *const argv[]);

#if !defined(TITLE_ID) || !defined(APP_NAME) || !defined(LOG_NAME)
#error "build with -DTITLE_ID=\"PPSA…\" -DAPP_NAME=\"…\" -DLOG_NAME=\"….log\" (tools/build-title.sh)"
#endif
#define DATA_DIR "/data/openmcm2"
#define TITLE_DIR "/data/homebrew/" TITLE_ID
#define LOG_PATH DATA_DIR "/" LOG_NAME

/* ---- RADV's ICD entry (the archive is linked whole by build-title.sh) ---- */
void *vk_icdGetInstanceProcAddr(void *instance, const char *name);
const void *ps5_vk_get_instance_proc_addr(void) { return (const void *)vk_icdGetInstanceProcAddr; }

/* ---- a toast on the TV ---- */
typedef struct notify_request { char useless1[45]; char message[3075]; } notify_request_t;
int sceKernelSendNotificationRequest(int, notify_request_t *, size_t, int);
void ps5_notify(const char *msg)
{
    notify_request_t req;
    memset(&req, 0, sizeof req);
    strncpy(req.message, msg, sizeof req.message - 1);
    sceKernelSendNotificationRequest(0, &req, sizeof req, 0);
}

/* ---- the log file: plain fd writes, so the crash handler can use the same fd ---- */
static int g_log_fd = -1;
/* The title's own stderr, kept apart: Rust may point fd 2 into the log (mm2-ps5-sys
 * capture_stderr), and the shell's lines must not go round through it again. */
static int g_err_fd = 2;
void ps5_log(const char *msg)
{
    size_t n = strlen(msg);
    if (g_log_fd >= 0) {
        (void)!write(g_log_fd, msg, n);
        (void)!write(g_log_fd, "\n", 1);
        fsync(g_log_fd);
    }
    (void)!write(g_err_fd, msg, n);
    (void)!write(g_err_fd, "\n", 1);
}

/* ---- what the crash handler reports ---- */
static char g_step[160] = "shell";
static volatile int g_udp_fd = -1;
static struct sockaddr_storage g_udp_addr;
static volatile socklen_t g_udp_len;

void ps5_crash_set_step(const char *step)
{
    size_t n = strlen(step);
    if (n >= sizeof g_step) n = sizeof g_step - 1;
    memcpy(g_step, step, n);
    g_step[n] = 0;
}
void ps5_crash_set_udp(int fd, const void *addr, unsigned len)
{
    if (len > sizeof g_udp_addr) return;
    memcpy(&g_udp_addr, addr, len);
    g_udp_len = len;
    g_udp_fd = fd;
}

static char *put_str(char *p, char *end, const char *s)
{
    while (*s && p < end) *p++ = *s++;
    return p;
}
static char *put_hex(char *p, char *end, uint64_t v)
{
    p = put_str(p, end, "0x");
    for (int shift = 60; shift >= 0; shift -= 4) {
        if (p < end) *p++ = "0123456789abcdef"[(v >> shift) & 15];
    }
    return p;
}
static char *put_dec(char *p, char *end, int v)
{
    char tmp[12];
    int i = 0;
    if (v < 0) { if (p < end) *p++ = '-'; v = -v; }
    do { tmp[i++] = (char)('0' + v % 10); v /= 10; } while (v && i < 11);
    while (i && p < end) *p++ = tmp[--i];
    return p;
}

static void on_crash(int sig, siginfo_t *info, void *ctx)
{
    char line[400];
    char *p = line, *end = line + sizeof line - 1;
    ucontext_t *uc = (ucontext_t *)ctx;
    p = put_str(p, end, "*** CRASH signal ");
    p = put_dec(p, end, sig);
    p = put_str(p, end, " addr ");
    p = put_hex(p, end, info ? (uint64_t)(uintptr_t)info->si_addr : 0);
    p = put_str(p, end, " code ");
    p = put_dec(p, end, info ? info->si_code : 0);
    p = put_str(p, end, " rip ");
    p = put_hex(p, end, uc ? (uint64_t)uc->uc_mcontext.mc_rip : 0);
    p = put_str(p, end, " rsp ");
    p = put_hex(p, end, uc ? (uint64_t)uc->uc_mcontext.mc_rsp : 0);
    p = put_str(p, end, " during: ");
    p = put_str(p, end, g_step);
    *p++ = '\n';
    size_t n = (size_t)(p - line);
    if (g_log_fd >= 0) { (void)!write(g_log_fd, line, n); fsync(g_log_fd); }
    (void)!write(g_err_fd, line, n);
    if (g_udp_fd >= 0) sendto(g_udp_fd, line, n, 0, (const struct sockaddr *)&g_udp_addr, g_udp_len);
    /* the default action: the system's own crash handling */
    signal(sig, SIG_DFL);
    raise(sig);
}

static int install_crash_handler(void)
{
    static const int sigs[] = {SIGSEGV, SIGBUS, SIGILL, SIGFPE, SIGABRT, SIGSYS};
    struct sigaction sa;
    memset(&sa, 0, sizeof sa);
    sa.sa_sigaction = on_crash;
    sa.sa_flags = SA_SIGINFO | SA_RESETHAND;
    sigemptyset(&sa.sa_mask);
    int failed = 0;
    for (size_t i = 0; i < sizeof sigs / sizeof sigs[0]; i++) {
        if (sigaction(sigs[i], &sa, NULL) != 0) failed++;
    }
    return failed;
}

/* ---- system information for Rust's log ---- */
void ps5_sysinfo(char *buf, size_t len)
{
    struct ps5_kernel_sw_version v;
    memset(&v, 0, sizeof v);
    v.size = sizeof v;
    int32_t rv = sceKernelGetSystemSwVersion(&v);
    size_t flex_avail = 0, flex_conf = 0;
    int32_t ra = sceKernelAvailableFlexibleMemorySize(&flex_avail);
    int32_t rc = sceKernelConfiguredFlexibleMemorySize(&flex_conf);
    int64_t direct = sceKernelGetDirectMemorySize();
    v.text[sizeof v.text - 1] = 0;
    snprintf(buf, len,
             "firmware '%s' (0x%08x, rc 0x%x); direct memory %lld MiB; flexible configured %zu MiB (rc 0x%x), "
             "available %zu MiB (rc 0x%x); tsc %llu Hz",
             v.text, v.version, (unsigned)rv, (long long)(direct >> 20), flex_conf >> 20, (unsigned)rc,
             flex_avail >> 20, (unsigned)ra, (unsigned long long)sceKernelGetTscFrequency());
}

/* The platform heap (malloc wrapped into direct memory, tools/radv-link.sh). */
void ps5_heapinfo(char *buf, size_t len)
{
    struct ps5_heap_stats s;
    memset(&s, 0, sizeof s);
    ps5_heap_stats(&s);
    snprintf(buf, len,
             "heap range %p+%zu MiB, mapped %zu MiB, peak %zu MiB, %u segments, %u arenas, %llu libc fallbacks",
             (void *)s.range_base, s.range_bytes >> 20, s.mapped_bytes >> 20, s.peak_bytes >> 20, s.segments,
             s.arenas, s.libc_fallbacks);
}

/* Every import of the eboot, as build-title.sh generated it: the loader binds an import the console
 * does not export to NULL without a word; logged here, before anything calls one. */
int ps5_import_count(void);
const char *ps5_import_null(int i);
static int log_null_imports(void)
{
    char line[256];
    int n = ps5_import_count(), missing = 0;
    for (int i = 0; i < n; i++) {
        const char *name = ps5_import_null(i);
        if (!name) continue;
        if (missing++ < 60) {
            snprintf(line, sizeof line, "shell: FAIL import not exported by this firmware: %s", name);
            ps5_log(line);
        }
    }
    snprintf(line, sizeof line, "shell: %d imports checked, %d bound to NULL", n, missing);
    ps5_log(line);
    return missing;
}

/* The title's Rust entry. Returns 0, or the number of things that failed. */
int mm2_title_main(const char *data_dir, const char *title_dir);

/* A line to the log file and, while the Rust side's UDP log is set up, to the Mac. */
static void exit_log(const char *msg)
{
    ps5_log(msg);
    if (g_udp_fd >= 0) {
        char line[200];
        int n = snprintf(line, sizeof line, "%s\n", msg);
        if (n > 0) sendto(g_udp_fd, line, (size_t)n < sizeof line ? (size_t)n : sizeof line - 1, 0,
                          (const struct sockaddr *)&g_udp_addr, g_udp_len);
    }
}

/* Leaving without exit(): every title built on this toolchain takes a SIGSYS in libkernel during
 * exit() (PS5_Vulkan docs/HARDWARE_FINDINGS.md, 2026-09-27; our T3 and G1 runs too), which the
 * console reports as a crash. First the system's way back to the home screen, as PS4 homebrew
 * leaves (sceSystemServiceLoadExec "exit"); if the process is still here after it, libkernel's
 * _exit, which skips libc's atexit handlers. Each step is logged, so a run shows which one ends it. */
__attribute__((noreturn)) static void leave(int status)
{
    char line[160];
    ps5_crash_set_step("exit: sceSystemServiceLoadExec");
    int rc = sceSystemServiceLoadExec("exit", NULL);
    snprintf(line, sizeof line, "shell: sceSystemServiceLoadExec(\"exit\") = 0x%08x", (unsigned)rc);
    exit_log(line);
    for (int i = 0; i < 30; i++) usleep(100000);
    exit_log("shell: still running 3 s after LoadExec; _exit");
    if (g_log_fd >= 0) close(g_log_fd);
    ps5_crash_set_step("exit: _exit");
    _exit(status);
}

int main(int argc, char **argv)
{
    (void)argc; (void)argv;
    ps5_fp_ieee();
    int err = dup(2);
    if (err >= 0) g_err_fd = err;
    mkdir(DATA_DIR, 0777);
    rename(LOG_PATH, LOG_PATH ".1");
    g_log_fd = open(LOG_PATH, O_WRONLY | O_CREAT | O_TRUNC, 0666);
    ps5_log(APP_NAME " shell up (" TITLE_ID ")");

    char line[256];
    int crash = install_crash_handler();
    snprintf(line, sizeof line, "shell: crash handler installed (%d of 6 signals refused)", crash);
    ps5_log(line);

    int null_imports = log_null_imports();
    if (null_imports) ps5_notify(APP_NAME ": some imports are missing on this firmware (see " LOG_PATH ")");

    int net = sceNetInit();
    snprintf(line, sizeof line, "shell: sceNetInit = 0x%08x", (unsigned)net);
    ps5_log(line);

    ps5_crash_set_step("shell: sceAgcInit");
    int32_t agc = sceAgcInit(8);
    snprintf(line, sizeof line, "shell: sceAgcInit(8) = 0x%08x", (unsigned)agc);
    ps5_log(line);
    if (agc != 0) ps5_notify(APP_NAME ": sceAgcInit failed (see " LOG_PATH ")");

    int hidden = sceSystemServiceHideSplashScreen();
    snprintf(line, sizeof line, "shell: sceSystemServiceHideSplashScreen = 0x%08x", (unsigned)hidden);
    ps5_log(line);

    ps5_notify(APP_NAME ": running (log: " LOG_PATH ")");
    ps5_crash_set_step("rust");
    int failures = mm2_title_main(DATA_DIR, TITLE_DIR) + null_imports;
    snprintf(line, sizeof line, "shell: mm2_title_main returned %d", failures);
    exit_log(line);
    leave(failures);
}
