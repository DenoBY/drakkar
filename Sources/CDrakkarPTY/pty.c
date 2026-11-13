#include "CDrakkarPTY.h"

#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <sched.h>
#include <signal.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/mman.h>
#include <sys/resource.h>
#include <sys/stat.h>
#include <sys/syscall.h>
#include <sys/wait.h>
#include <termios.h>
#include <unistd.h>

// The same number on every architecture; older headers do not name it.
#ifndef SYS_close_range
#define SYS_close_range 436
#endif

/// The kernel's sigaction: all zero is SIG_DFL with no flags, whatever the architecture's layout.
struct kernel_sigaction {
  void (*handler)(int);
  unsigned long flags;
  void (*restorer)(void);
  unsigned long mask;
};

/// One entry of getdents64.
struct directory_entry {
  unsigned long long inode;
  long long offset;
  unsigned short length;
  unsigned char type;
  char name[];
};

/// What the child of drakkar_spawn needs, and the error that kept it from running the program.
typedef struct {
  const drakkar_spawn_request *request;
  /// The PATH a name is looked up on: the host's own, as posix_spawnp's.
  const char *path;
  /// Where to stop closing descriptors one by one, on a kernel with neither close_range nor /proc.
  long descriptor_limit;
  volatile int error;
} spawn_child;

// The child runs on the host's memory until it runs the program (CLONE_VM), and another thread of the host may hold
// any lock of libc: it makes system calls only, through libc's thin wrappers, and writes nothing but its own stack,
// `error` and the errno of the calling thread, which sleeps until the child is done. Signal sets are the kernel's, 64
// bits.

/// Sets every signal back to its default: a handler would run on the host's memory, and what the host ignores goes
/// back to its default for the program too.
static void reset_signals(void) {
  struct kernel_sigaction none = {0};
  for (int sig = 1; sig <= 64; sig++) {
    if (sig != SIGKILL && sig != SIGSTOP) syscall(SYS_rt_sigaction, sig, &none, NULL, sizeof none.mask);
  }
}

/// Makes `fd`, or /dev/null opened with `flags` when it is negative, the descriptor `target`.
static int place_stdio(int fd, int target, int flags) {
  if (fd < 0) {
    int opened = open("/dev/null", flags);
    if (opened < 0) return errno;
    if (opened == target) return 0;
    int status = dup2(opened, target) < 0 ? errno : 0;
    close(opened);
    return status;
  }
  // dup2 onto itself would leave it close-on-exec.
  if (fd == target) {
    int fdflags = fcntl(fd, F_GETFD);
    return fdflags < 0 || fcntl(fd, F_SETFD, fdflags & ~FD_CLOEXEC) < 0 ? errno : 0;
  }
  return dup2(fd, target) < 0 ? errno : 0;
}

/// The descriptor a name of /proc/self/fd is, -1 for "." and "..".
static int parse_descriptor(const char *name) {
  if (*name == '\0') return -1;
  int fd = 0;
  for (; *name != '\0'; name++) {
    if (*name < '0' || *name > '9' || fd > 100000000) return -1;
    fd = fd * 10 + (*name - '0');
  }
  return fd;
}

/// Closes every descriptor above stderr: close_range from Linux 5.9, before it each one /proc/self/fd lists, without
/// /proc each up to `limit`.
static void close_others(long limit) {
  if (syscall(SYS_close_range, 3U, ~0U, 0U) == 0) return;
  int folder = open("/proc/self/fd", O_RDONLY | O_DIRECTORY | O_CLOEXEC);
  if (folder < 0) {
    for (long fd = STDERR_FILENO + 1; fd < limit; fd++) close((int)fd);
    return;
  }
  long buffer[512];
  // Read again from the start until a pass finds nothing to close.
  for (int closed = 1; closed;) {
    closed = 0;
    if (lseek(folder, 0, SEEK_SET) < 0) break;
    long count;
    while ((count = syscall(SYS_getdents64, folder, buffer, sizeof buffer)) > 0) {
      for (long at = 0; at < count;) {
        struct directory_entry *entry = (struct directory_entry *)((char *)buffer + at);
        at += entry->length;
        int fd = parse_descriptor(entry->name);
        if (fd > STDERR_FILENO && fd != folder) {
          close(fd);
          closed = 1;
        }
      }
    }
  }
  close(folder);
}

/// Runs the program, a name without a `/` looked up on `path` as posix_spawnp does; returns only when it cannot,
/// with the errno.
static int run_program(const drakkar_spawn_request *request, const char *path) {
  const char *program = request->program;
  size_t name = 0;
  int has_slash = 0;
  for (; program[name] != '\0'; name++) has_slash |= program[name] == '/';
  if (!request->search_path || has_slash) {
    execve(program, request->argv, request->envp);
    return errno;
  }
  char candidate[PATH_MAX];
  int denied = 0;
  for (const char *folder = path;;) {
    const char *end = folder;
    while (*end != '\0' && *end != ':') end++;
    size_t length = (size_t)(end - folder);
    if (length + 1 + name + 1 <= sizeof candidate) {
      memcpy(candidate, folder, length);
      // An empty entry is the current folder.
      if (length > 0) candidate[length++] = '/';
      memcpy(candidate + length, program, name + 1);
      execve(candidate, request->argv, request->envp);
      switch (errno) {
      case EACCES:
        denied = 1;
        break;
      case ENOENT:
      case ENOTDIR:
      case ELOOP:
      case ENAMETOOLONG:
      case ESTALE:
      case ENODEV:
      case ETIMEDOUT:
        break;
      default:
        return errno;
      }
    }
    if (*end == '\0') break;
    folder = end + 1;
  }
  return denied ? EACCES : ENOENT;
}

static int start_child(void *argument) {
  spawn_child *child = argument;
  const drakkar_spawn_request *request = child->request;
  reset_signals();
  int error = 0;
  if (request->new_session) {
    if (setsid() < 0) error = errno;
  } else if (request->new_group) {
    if (setpgid(0, 0) < 0) error = errno;
  }
  if (error == 0 && request->terminal != NULL) {
    // Opened without O_NOCTTY by the leader of a new session, the terminal becomes its controlling one.
    int terminal = open(request->terminal, O_RDWR);
    if (terminal < 0) error = errno;
    for (int target = STDIN_FILENO; error == 0 && target <= STDERR_FILENO; target++) {
      if (terminal != target && dup2(terminal, target) < 0) error = errno;
    }
  } else if (error == 0) {
    error = place_stdio(request->stdin_fd, STDIN_FILENO, O_RDONLY);
    if (error == 0) error = place_stdio(request->stdout_fd, STDOUT_FILENO, O_WRONLY);
    if (error == 0) error = place_stdio(request->stderr_fd, STDERR_FILENO, O_WRONLY);
  }
  if (error == 0 && request->directory != NULL && chdir(request->directory) < 0) error = errno;
  if (error == 0) {
    // In the child, not before the start: SwiftNIO accepts connections without SOCK_CLOEXEC, and one another thread
    // accepts meanwhile would stay open in the program, as a session that held a client's socket kept its proxy
    // running.
    close_others(child->descriptor_limit);
    unsigned long unblocked = 0;
    syscall(SYS_rt_sigprocmask, SIG_SETMASK, &unblocked, NULL, sizeof unblocked);
    error = run_program(request, child->path);
  }
  child->error = error;
  _exit(127);
}

int drakkar_spawn(const drakkar_spawn_request *request, pid_t *pid) {
  spawn_child child = {.request = request, .path = NULL, .descriptor_limit = 65536, .error = 0};
  if (request->search_path) {
    const char *path = getenv("PATH");
    child.path = path != NULL ? path : "/usr/local/bin:/usr/bin:/bin";
  }
  // A descriptor is the lowest one free, so the host's stay below the count it holds: a limit of 2^30, as some
  // containers set, would take a close for each.
  struct rlimit limit;
  if (getrlimit(RLIMIT_NOFILE, &limit) == 0 && limit.rlim_cur < (rlim_t)child.descriptor_limit) {
    child.descriptor_limit = (long)limit.rlim_cur;
  }
  // The child's own stack: a name looked up takes PATH_MAX of it.
  size_t size = 64 * 1024;
  void *stack = mmap(NULL, size, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANONYMOUS | MAP_STACK, -1, 0);
  if (stack == MAP_FAILED) return errno;
  // No signal reaches the child before it sets their handlers back to the defaults.
  unsigned long all = ~0UL;
  unsigned long kept = 0;
  syscall(SYS_rt_sigprocmask, SIG_SETMASK, &all, &kept, sizeof all);
  // The calling thread sleeps until the child runs the program or gives up (CLONE_VFORK); the child closes in a copy
  // of the descriptor table, not the host's.
  pid_t started = clone(start_child, (char *)stack + size, CLONE_VM | CLONE_VFORK | SIGCHLD, &child);
  int error = started < 0 ? errno : child.error;
  syscall(SYS_rt_sigprocmask, SIG_SETMASK, &kept, NULL, sizeof kept);
  munmap(stack, size);
  if (started < 0) return error;
  if (error != 0) {
    int status;
    while (waitpid(started, &status, 0) < 0 && errno == EINTR) {
    }
    return error;
  }
  *pid = started;
  return 0;
}

int drakkar_pipe(int ends[2]) { return pipe2(ends, O_CLOEXEC) == 0 ? 0 : errno; }

int drakkar_pty_open(unsigned short cols, unsigned short rows, int *controller, char *terminal, size_t size) {
  int fd = posix_openpt(O_RDWR | O_NOCTTY | O_CLOEXEC);
  if (fd < 0) return errno;
  if (grantpt(fd) != 0 || unlockpt(fd) != 0) {
    int error = errno;
    close(fd);
    return error;
  }
  int error = ptsname_r(fd, terminal, size);
  if (error != 0) {
    close(fd);
    return error;
  }
  struct winsize window = {.ws_row = rows, .ws_col = cols};
  if (ioctl(fd, TIOCSWINSZ, &window) != 0) {
    error = errno;
    close(fd);
    return error;
  }
  *controller = fd;
  return 0;
}

int drakkar_pty_resize(int controller, unsigned short cols, unsigned short rows) {
  struct winsize window = {.ws_row = rows, .ws_col = cols};
  return ioctl(controller, TIOCSWINSZ, &window) == 0 ? 0 : errno;
}

int drakkar_pidfd_open(pid_t pid, int *fd) {
#ifdef SYS_pidfd_open
  long opened = syscall(SYS_pidfd_open, pid, 0);
  if (opened < 0) return errno;
  *fd = (int)opened;
  return 0;
#else
  (void)pid;
  (void)fd;
  return ENOSYS;
#endif
}

int drakkar_copy_file_range(int source, int destination) {
  int any = 0;
  for (;;) {
    ssize_t copied = copy_file_range(source, NULL, destination, NULL, (size_t)1 << 30, 0);
    // Nothing on the first call is no proof of an empty file: procfs, sysfs and some FUSE file systems answer 0 to
    // copy_file_range before Linux 5.19. Reads tell.
    if (copied == 0) return any ? 0 : EINVAL;
    if (copied > 0) any = 1;
    if (copied < 0) {
      if (errno == EINTR) continue;
      return errno;
    }
  }
}

int drakkar_birth_time(const char *path, long long *seconds, unsigned int *nanoseconds) {
  struct statx info;
  if (statx(AT_FDCWD, path, 0, STATX_BTIME, &info) != 0) return errno;
  if (!(info.stx_mask & STATX_BTIME)) return ENODATA;
  *seconds = info.stx_btime.tv_sec;
  *nanoseconds = info.stx_btime.tv_nsec;
  return 0;
}

int drakkar_rename_exchange(const char *first, const char *second) {
#ifdef SYS_renameat2
  // RENAME_EXCHANGE of <linux/fs.h>, which neither libc's headers bring in.
  if (syscall(SYS_renameat2, AT_FDCWD, first, AT_FDCWD, second, 1 << 1) != 0) return errno;
  return 0;
#else
  (void)first;
  (void)second;
  return ENOSYS;
#endif
}
