/* PS5_RUFFLE_DLSTUBS_V1 — a title cannot dlopen (the SDK's loader makes raw syscalls, which a
 * title may not execute, and the sandbox has no modules for it to find). ash's "loaded" feature,
 * which wgpu-hal turns on, references these through libloading; nothing calls them (src/gpu.rs
 * builds ash's Entry from the statically linked RADV), but the link must resolve them. They answer
 * "no" and bind before any stub library's names (--version-script keeps them local).
 * SPDX-License-Identifier: GPL-3.0-or-later */
void *dlopen(const char *file, int mode) { (void)file; (void)mode; return 0; }
void *dlsym(void *handle, const char *symbol) { (void)handle; (void)symbol; return 0; }
int dlclose(void *handle) { (void)handle; return -1; }
const char *dlerror(void) { return "dlopen is not available in a PS5 title"; }

/* FreeBSD calls a title's libc does not export. The game's winit has an X11/Wayland backend that
 * is compiled for a FreeBSD-shaped target (rustix, through calloop/polling/x11rb); a title never
 * runs it (the game draws through its own Host, game/src/run.rs), but the link must resolve these.
 * They fail as a kernel without them would. */
#include <errno.h>
#include <stddef.h>
#include <sys/types.h>
int dup3(int oldfd, int newfd, int flags) { (void)oldfd; (void)newfd; (void)flags; errno = ENOSYS; return -1; }
int procctl(int idtype, long id, int cmd, void *data) { (void)idtype; (void)id; (void)cmd; (void)data; errno = ENOSYS; return -1; }
int sethostname(const char *name, int len) { (void)name; (void)len; errno = ENOSYS; return -1; }
int setdomainname(const char *name, int len) { (void)name; (void)len; errno = ENOSYS; return -1; }
