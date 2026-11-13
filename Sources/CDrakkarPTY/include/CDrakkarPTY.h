#ifndef CDRAKKAR_PTY_H
#define CDRAKKAR_PTY_H

#include <stddef.h>
#include <sys/types.h>

/// How drakkar_spawn starts a program.
typedef struct {
  /// An absolute path, or a name looked up on PATH when `search_path` is set.
  const char *program;
  /// The arguments, NULL-terminated, the program's name first.
  char *const *argv;
  /// NAME=value entries, NULL-terminated.
  char *const *envp;
  /// The folder the program starts in, NULL for the caller's.
  const char *directory;
  /// The descriptors that become the program's stdin, stdout and stderr; -1 for /dev/null.
  int stdin_fd;
  int stdout_fd;
  int stderr_fd;
  /// The path of a terminal's other end, NULL for none: the program, the leader of a session of its own, opens
  /// it as stdin, stdout and stderr, and it becomes the session's controlling terminal. The stdio
  /// descriptors are ignored then.
  const char *terminal;
  /// Nonzero to start the program in a session of its own (setsid).
  int new_session;
  /// Nonzero to start the program in a process group of its own.
  int new_group;
  /// Nonzero to look `program` up on PATH.
  int search_path;
} drakkar_spawn_request;

/// Starts a program as posix_spawn does, from a child that shares the caller's memory until it runs the program
/// (clone with CLONE_VM and CLONE_VFORK): every signal back to its default and none blocked, so it sees SIGTERM
/// and SIGHUP whatever thread starts it, and no descriptor of the caller's but its stdio. The child closes the others
/// itself, so one another thread opens without close-on-exec as it starts is closed too: posix_spawn of musl can
/// close only descriptors listed before it.
///
/// @return 0, or the errno that kept the program from starting: ENOENT or EACCES for a name not found on PATH.
int drakkar_spawn(const drakkar_spawn_request *request, pid_t *pid);

/// Opens a pipe whose two ends are close-on-exec: a program gets one only as its stdio.
///
/// @return 0, or an errno.
int drakkar_pipe(int ends[2]);

/// Opens a new pseudo-terminal of `cols` by `rows` cells.
///
/// The controlling end is close-on-exec; the other end is not kept open: drakkar_spawn opens it by name in the
/// program, which makes it the program's controlling terminal.
///
/// @param terminal Where the other end's path goes, `size` bytes.
/// @return 0, or an errno.
int drakkar_pty_open(unsigned short cols, unsigned short rows, int *controller, char *terminal, size_t size);

/// Gives a pseudo-terminal a new size; its foreground process group gets SIGWINCH.
///
/// @return 0, or an errno.
int drakkar_pty_resize(int controller, unsigned short cols, unsigned short rows);

/// Opens a descriptor of the process `pid`, close-on-exec, which polls readable once the process ended: the end of
/// a process that is not the caller's child, met as an event.
///
/// @return 0, or an errno: ESRCH when there is no such process, ENOSYS before Linux 5.3.
int drakkar_pidfd_open(pid_t pid, int *fd);

/// Copies what is left of the open file `source` into `destination`, both from their offsets, with
/// copy_file_range: the kernel moves the bytes, or shares their blocks where the file system can (Btrfs, XFS).
///
/// @return 0, or an errno: EXDEV, ENOSYS, EINVAL, EOPNOTSUPP and the like mean this kernel or file system cannot
///   copy the pair this way, and plain reads and writes still can, from the offsets this call left. Nothing copied
///   at all is EINVAL too: an empty file costs reads nothing, and a file system that answers 0 for one that is not
///   empty gets read.
int drakkar_copy_file_range(int source, int destination);

/// When the item at `path` was made, by statx's birth time, its links followed.
///
/// @return 0, or an errno: ENODATA when the file system keeps no birth time or does not tell it.
int drakkar_birth_time(const char *path, long long *seconds, unsigned int *nanoseconds);

/// Puts the items at `first` and `second`, both there, in each other's place in one step, with
/// renameat2(RENAME_EXCHANGE): neither libc gives the function its name in every version, so it is the system call.
///
/// @return 0, or an errno: ENOSYS before Linux 3.15, EINVAL where the file system cannot swap.
int drakkar_rename_exchange(const char *first, const char *second);

#endif
