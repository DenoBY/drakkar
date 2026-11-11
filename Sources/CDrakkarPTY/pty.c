#include "CDrakkarPTY.h"

#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <signal.h>
#include <spawn.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/stat.h>
#include <sys/syscall.h>
#include <termios.h>
#include <unistd.h>

static int add_stdio(posix_spawn_file_actions_t *actions, int target, int fd, int flags) {
  if (fd < 0) return posix_spawn_file_actions_addopen(actions, target, "/dev/null", flags, 0);
  return posix_spawn_file_actions_adddup2(actions, fd, target);
}

/// Marks every descriptor above stderr close-on-exec, so a program the host starts gets only its stdio: SwiftNIO
/// accepts connections without SOCK_CLOEXEC, and a session that held a client's socket kept its proxy running.
static void close_others_on_exec(void) {
  DIR *folder = opendir("/proc/self/fd");
  if (folder == NULL) return;
  int own = dirfd(folder);
  struct dirent *entry;
  while ((entry = readdir(folder)) != NULL) {
    char *end;
    long fd = strtol(entry->d_name, &end, 10);
    if (*end != '\0' || fd <= STDERR_FILENO || fd == own) continue;
    int flags = fcntl((int)fd, F_GETFD);
    if (flags >= 0 && (flags & FD_CLOEXEC) == 0) fcntl((int)fd, F_SETFD, flags | FD_CLOEXEC);
  }
  closedir(folder);
}

int drakkar_spawn(const drakkar_spawn_request *request, pid_t *pid) {
  close_others_on_exec();
  posix_spawn_file_actions_t actions;
  int status = posix_spawn_file_actions_init(&actions);
  if (status != 0) return status;
  posix_spawnattr_t attributes;
  status = posix_spawnattr_init(&attributes);
  if (status != 0) {
    posix_spawn_file_actions_destroy(&actions);
    return status;
  }
  if (request->terminal != NULL) {
    // Opened without O_NOCTTY by the leader of a new session, the terminal becomes its controlling one.
    status = posix_spawn_file_actions_addopen(&actions, STDIN_FILENO, request->terminal, O_RDWR, 0);
    if (status == 0) status = posix_spawn_file_actions_adddup2(&actions, STDIN_FILENO, STDOUT_FILENO);
    if (status == 0) status = posix_spawn_file_actions_adddup2(&actions, STDIN_FILENO, STDERR_FILENO);
  } else {
    status = add_stdio(&actions, STDIN_FILENO, request->stdin_fd, O_RDONLY);
    if (status == 0) status = add_stdio(&actions, STDOUT_FILENO, request->stdout_fd, O_WRONLY);
    if (status == 0) status = add_stdio(&actions, STDERR_FILENO, request->stderr_fd, O_WRONLY);
  }
  if (status == 0 && request->directory != NULL) {
    status = posix_spawn_file_actions_addchdir_np(&actions, request->directory);
  }
  // The threads of Swift's runtime block most signals and a child inherits the mask of the thread that starts
  // it; what the host handles or ignores goes back to its default too.
  sigset_t defaults;
  sigfillset(&defaults);
  sigdelset(&defaults, SIGKILL);
  sigdelset(&defaults, SIGSTOP);
  sigset_t unblocked;
  sigemptyset(&unblocked);
  short flags = POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK;
  if (request->new_session) {
    flags |= POSIX_SPAWN_SETSID;
  } else if (request->new_group) {
    flags |= POSIX_SPAWN_SETPGROUP;
    if (status == 0) status = posix_spawnattr_setpgroup(&attributes, 0);
  }
  if (status == 0) status = posix_spawnattr_setsigdefault(&attributes, &defaults);
  if (status == 0) status = posix_spawnattr_setsigmask(&attributes, &unblocked);
  if (status == 0) status = posix_spawnattr_setflags(&attributes, flags);
  if (status == 0) {
    status = request->search_path
                 ? posix_spawnp(pid, request->program, &actions, &attributes, request->argv, request->envp)
                 : posix_spawn(pid, request->program, &actions, &attributes, request->argv, request->envp);
  }
  posix_spawnattr_destroy(&attributes);
  posix_spawn_file_actions_destroy(&actions);
  return status;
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
