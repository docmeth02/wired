/* What libwired uses of POSIX, for Windows. MinGW has the threads and most of the C library; sockets behave here as on
   other systems. What a client doesn't need, such as processes, users and links, exists but always fails with ENOSYS.
   This file is included before all others when libwired is built for Windows, and by the headers beside it. */

#ifndef WI_WINDOWS_H
#define WI_WINDOWS_H 1

#ifndef _WIN32_WINNT
#define _WIN32_WINNT 0x0A00
#endif

/* localtime_r() and gmtime_r() */
#define _POSIX_THREAD_SAFE_FUNCTIONS 200809L

#define WIN32_LEAN_AND_MEAN
#define NOGDI
#define NOMINMAX

#include <winsock2.h>
#include <ws2tcpip.h>
#include <direct.h>
#include <errno.h>
#include <fcntl.h>
#include <io.h>
#include <process.h>
#include <pthread.h>
#include <stdarg.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include <sys/stat.h>
#include <sys/time.h>
#include <sys/types.h>
#include <time.h>
#include <unistd.h>

#undef interface

typedef unsigned int			uid_t;
typedef unsigned int			gid_t;
typedef unsigned short			nlink_t;
typedef int						suseconds_t;

/* Sockets. They are int as everywhere else: Windows only uses the lower 32 bits of its handles. */

#define SHUT_RD					SD_RECEIVE
#define SHUT_WR					SD_SEND
#define SHUT_RDWR				SD_BOTH

struct wi_windows_pollfd {
	int							fd;
	short						events;
	short						revents;
};

int								wi_windows_errno(int);
void							wi_windows_clear_socket_error(void);
void							wi_windows_set_errno_from_socket(void);
void							wi_windows_start_sockets(void);

int								wi_windows_socket(int, int, int);
int								wi_windows_socketpair(int [2]);
int								wi_windows_connect(int, const struct sockaddr *, socklen_t);
int								wi_windows_bind(int, const struct sockaddr *, socklen_t);
int								wi_windows_listen(int, int);
int								wi_windows_accept(int, struct sockaddr *, socklen_t *);
int								wi_windows_getsockname(int, struct sockaddr *, socklen_t *);
int								wi_windows_getpeername(int, struct sockaddr *, socklen_t *);
int								wi_windows_getsockopt(int, int, int, void *, socklen_t *);
int								wi_windows_setsockopt(int, int, int, const void *, socklen_t);
int								wi_windows_shutdown(int, int);
void							wi_windows_cancel(int);
int								wi_windows_closesocket(int);
int								wi_windows_set_blocking(int, int);
int								wi_windows_poll(struct wi_windows_pollfd *, unsigned long, int);
ssize_t							wi_windows_recv(int, void *, size_t);
ssize_t							wi_windows_send(int, const void *, size_t);
ssize_t							wi_windows_recvfrom(int, void *, size_t, int, struct sockaddr *, socklen_t *);
ssize_t							wi_windows_sendto(int, const void *, size_t, int, const struct sockaddr *, socklen_t);
const char *					wi_windows_gai_strerror(int);
char *							wi_windows_strerror(int);

#define socket(a, b, c)			wi_windows_socket(a, b, c)
#define connect(a, b, c)		wi_windows_connect(a, b, c)
#define bind(a, b, c)			wi_windows_bind(a, b, c)
#define listen(a, b)			wi_windows_listen(a, b)
#define accept(a, b, c)			wi_windows_accept(a, b, c)
#define getsockname(a, b, c)	wi_windows_getsockname(a, b, c)
#define getpeername(a, b, c)	wi_windows_getpeername(a, b, c)
#define getsockopt(a, b, c, d, e)		wi_windows_getsockopt(a, b, c, d, e)
#define setsockopt(a, b, c, d, e)		wi_windows_setsockopt(a, b, c, d, e)
#define shutdown(a, b)			wi_windows_shutdown(a, b)
#define pollfd					wi_windows_pollfd
#define poll(a, b, c)			wi_windows_poll(a, b, c)
#define recvfrom(a, b, c, d, e, f)		wi_windows_recvfrom(a, b, c, d, e, f)
#define sendto(a, b, c, d, e, f)		wi_windows_sendto(a, b, c, d, e, f)
#undef gai_strerror
#define gai_strerror(a)			wi_windows_gai_strerror(a)
#define strerror(a)				wi_windows_strerror(a)

/* The C library */

void							arc4random_buf(void *, size_t);
int								setenv(const char *, const char *, int);
int								unsetenv(const char *);
char *							strptime(const char *, const char *, struct tm *);

/* with the arguments in the order of BSD */
#define qsort_r(base, count, size, context, compare)	qsort_s(base, count, size, compare, context)
#define realpath(path, resolved_path)					_fullpath(resolved_path, path, MAX_PATH)

#ifndef S_ISLNK
#define S_ISLNK(mode)			0
#endif

#ifndef S_ISSOCK
#define S_ISSOCK(mode)			0
#endif

#define lstat(path, sb)			stat(path, sb)
#define fsync(fd)				_commit(fd)
#define mkdir(path, mode)		_mkdir(path)

/* Users, processes and what else only fails */

struct passwd {
	char						*pw_name;
	char						*pw_dir;
	uid_t						pw_uid;
	gid_t						pw_gid;
};

struct group {
	char						*gr_name;
	gid_t						gr_gid;
};

struct utsname {
	char						sysname[32];
	char						release[32];
	char						machine[32];
};

struct statvfs {
	unsigned long				f_bsize, f_frsize, f_fsid, f_flag, f_namemax;
	unsigned long long			f_blocks, f_bfree, f_bavail, f_files, f_ffree, f_favail;
};

uid_t							getuid(void);
uid_t							geteuid(void);
gid_t							getgid(void);
gid_t							getegid(void);
int								setuid(uid_t);
int								setgid(gid_t);
int								setgroups(int, const gid_t *);
int								initgroups(const char *, gid_t);
struct passwd *					getpwnam(const char *);
struct passwd *					getpwuid(uid_t);
int								getpwnam_r(const char *, struct passwd *, char *, size_t, struct passwd **);
int								getpwuid_r(uid_t, struct passwd *, char *, size_t, struct passwd **);
struct group *					getgrnam(const char *);
struct group *					getgrgid(gid_t);
int								chown(const char *, uid_t, gid_t);
int								fchown(int, uid_t, gid_t);
int								fchdir(int);
int								fork(void);
int								kill(int, int);
int								link(const char *, const char *);
int								symlink(const char *, const char *);
ssize_t							readlink(const char *, char *, size_t);
int								setsid(void);
int								sethostname(const char *, size_t);
int								getdtablesize(void);
int								uname(struct utsname *);
int								statvfs(const char *, struct statvfs *);
int								waitpid(int, int *, int);

#define WNOHANG					1
#define WIFEXITED(status)		1
#define WEXITSTATUS(status)		(status)
#define WIFSIGNALED(status)		0
#define WTERMSIG(status)		0

/* The system log */

#define LOG_CRIT				2
#define LOG_ERR					3
#define LOG_WARNING				4
#define LOG_INFO				6
#define LOG_DEBUG				7
#define LOG_PID					1
#define LOG_NDELAY				8
#define LOG_DAEMON				(3 << 3)

void							openlog(const char *, int, int);
void							syslog(int, const char *, ...);
void							closelog(void);

#endif /* WI_WINDOWS_H */
