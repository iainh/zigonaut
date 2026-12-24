/* C headers for the WayStep frontend and WayStep's toolkit, translated by
 * build.zig as @import("waystep-c"). The toolkit's modules import the same
 * module as "c", so it has what they need too: wstk-client.h, and the
 * headers the frontend uses beyond it. */
#define _GNU_SOURCE
#include "wstk-client.h"
#include <pty.h>
#include <signal.h>
#include <spawn.h>
#include <sys/ioctl.h>
#include <sys/eventfd.h>
#include <sys/wait.h>
#include <sys/resource.h>
#include <sys/syscall.h>
