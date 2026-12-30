/* What libwired uses of POSIX, for Windows. MinGW has the threads and most of the C library; sockets behave here as on
   other systems, and so do files, see wi-windows-files.c. What only makes sense there, such as users and other processes,
   exists but always fails with ENOSYS.
   This file is included before all others when libwired is built for Windows, and by the headers beside it. */

#ifndef WI_WINDOWS_H
#define WI_WINDOWS_H 1

#ifndef _WIN32_WINNT
#define _WIN32_WINNT 0x0A00
#endif

/* off_t */
#define _FILE_OFFSET_BITS		64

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
#include <signal.h>
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include <sys/param.h>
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
void *							memmem(const void *, size_t, const void *, size_t);
char *							strptime(const char *, const char *, struct tm *);
struct tm *						wi_windows_localtime_r(const time_t *, struct tm *);
struct tm *						wi_windows_gmtime_r(const time_t *, struct tm *);

#define localtime_r(a, b)		wi_windows_localtime_r(a, b)
#define gmtime_r(a, b)			wi_windows_gmtime_r(a, b)
#define timegm(a)				_mkgmtime(a)
char *							strsep(char **, const char *);

/* with the arguments in the order of BSD */
#define qsort_r(base, count, size, context, compare)	qsort_s(base, count, size, compare, context)

/* Files */

#undef MAXPATHLEN
#define MAXPATHLEN				4096
#define MAXSYMLINKS				32

#undef S_IFLNK
#undef S_ISLNK
#define S_IFLNK					0xA000
#define S_ISLNK(mode)			(((mode) & S_IFMT) == S_IFLNK)

#ifndef S_ISSOCK
#define S_ISSOCK(mode)			0
#endif

#define O_CLOEXEC				_O_NOINHERIT
#define O_NONBLOCK				0
/* these are not in the C library, which never gets to see them */
#define O_NOFOLLOW				0x10000000
#define O_DIRECTORY				0x20000000

#define AT_FDCWD				-100
#define AT_EACCESS				1

#define LOCK_SH					1
#define LOCK_EX					2
#define LOCK_NB					4
#define LOCK_UN					8

#define DT_UNKNOWN				0
#define DT_DIR					4
#define DT_REG					8
#define DT_LNK					10

/* That of the C library has only 16 bits for the number of a file. */
struct wi_windows_stat {
	unsigned int				st_dev;
	unsigned long long			st_ino;
	unsigned int				st_mode;
	unsigned int				st_nlink;
	uid_t						st_uid;
	gid_t						st_gid;
	unsigned int				st_rdev;
	long long					st_size;
	long long					st_blocks;
	unsigned int				st_blksize;
	time_t						st_atime;
	time_t						st_mtime;
	time_t						st_ctime;
	time_t						st_birthtime;
	struct timespec				st_mtim;
};

struct wi_windows_dirent {
	unsigned char				d_type;
	char						d_name[1024];
};

struct wi_windows_dir;
struct statvfs;

char *							wi_windows_path_from_native(const char *);
int								wi_windows_is_hidden(const char *);
int								wi_windows_access(const char *, int);
int								wi_windows_stat(const char *, struct wi_windows_stat *);
int								wi_windows_lstat(const char *, struct wi_windows_stat *);
int								wi_windows_fstat(int, struct wi_windows_stat *);
int								wi_windows_link(const char *, const char *);
int								wi_windows_statvfs(const char *, struct statvfs *);
int								wi_windows_open(const char *, int, ...);
HANDLE WINAPI					wi_windows_create_private_file(LPCWSTR, DWORD, DWORD, LPSECURITY_ATTRIBUTES, DWORD, DWORD, HANDLE);
ssize_t							wi_windows_pread(int, void *, size_t, long long);
FILE *							wi_windows_fdopen(int, const char *);
FILE *							wi_windows_fopen(const char *, const char *);
FILE *							wi_windows_freopen(const char *, const char *, FILE *);
FILE *							wi_windows_tmpfile(void);
int								wi_windows_mkstemp(char *);
int								wi_windows_ftruncate(int, long long);
int								wi_windows_truncate(const char *, long long);
int								wi_windows_chmod(const char *, int);
int								wi_windows_fchmod(int, int);
int								wi_windows_flock(int, int);
int								wi_windows_hold(const char *);
int								wi_windows_isatty(int);
int								wi_windows_mkdir(const char *, int);
int								wi_windows_chdir(const char *);
int								wi_windows_unlink(const char *);
int								wi_windows_rmdir(const char *);
int								wi_windows_rename(const char *, const char *);
int								wi_windows_rename_exclusive(const char *, const char *);
ssize_t							wi_windows_readlink(const char *, char *, size_t);
int								wi_windows_symlink(const char *, const char *);
char *							wi_windows_realpath(const char *, char *);
struct wi_windows_dir *			wi_windows_opendir(const char *);
struct wi_windows_dirent *		wi_windows_readdir(struct wi_windows_dir *);
int								wi_windows_closedir(struct wi_windows_dir *);

#undef stat
#undef lstat
#undef fstat
#undef ino_t
#undef open
#undef ftruncate
#undef truncate
#define stat					wi_windows_stat
#define lstat(a, b)				wi_windows_lstat(a, b)
#define fstat(a, b)				wi_windows_fstat(a, b)
#define ino_t					unsigned long long
#define link(a, b)				wi_windows_link(a, b)
#define statvfs(a, b)			wi_windows_statvfs(a, b)
#define open(...)				wi_windows_open(__VA_ARGS__)
#define faccessat(a, b, c, d)	wi_windows_access(b, c)
#define pread(a, b, c, d)		wi_windows_pread(a, b, c, d)
#define fdopen(a, b)			wi_windows_fdopen(a, b)
#define fopen(a, b)				wi_windows_fopen(a, b)
#define freopen(a, b, c)		wi_windows_freopen(a, b, c)
#define mkstemp(a)				wi_windows_mkstemp(a)
#define ftruncate(a, b)			wi_windows_ftruncate(a, b)
#define truncate(a, b)			wi_windows_truncate(a, b)
#define chmod(a, b)				wi_windows_chmod(a, b)
#define fchmod(a, b)			wi_windows_fchmod(a, b)
#define flock(a, b)				wi_windows_flock(a, b)
#define isatty(a)				wi_windows_isatty(a)
#define fsync(a)				_commit(a)
#define mkdir(a, b)				wi_windows_mkdir(a, b)
#define chdir(a)				wi_windows_chdir(a)
#define unlink(a)				wi_windows_unlink(a)
#define rmdir(a)				wi_windows_rmdir(a)
#define rename(a, b)			wi_windows_rename(a, b)
#define readlink(a, b, c)		wi_windows_readlink(a, b, c)
#define symlink(a, b)			wi_windows_symlink(a, b)
#define realpath(a, b)			wi_windows_realpath(a, b)
#define DIR						struct wi_windows_dir
#define dirent					wi_windows_dirent
#define opendir(a)				wi_windows_opendir(a)
#define readdir(a)				wi_windows_readdir(a)
#define closedir(a)				wi_windows_closedir(a)

/* Signals. A process gets those of others through events, see wi_windows_signal_event_name(). */

#define SIGHUP					1
#define SIGBUS					10
#define SIGPIPE					13
#define SIGUSR1					30
#define SIGUSR2					31

void							wi_windows_receive_signals(const int *, int);
int								wi_windows_wait_for_signals(const int *, int);
void							(*wi_windows_signal(int, void (*)(int)))(int);

#define signal(a, b)			wi_windows_signal(a, b)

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

/* there is no limit for one process that could be changed */
typedef unsigned long long		rlim_t;

struct rlimit {
	rlim_t						rlim_cur;
	rlim_t						rlim_max;
};

#define RLIMIT_NOFILE			8
/* the most that _setmaxstdio() accepts; sockets don't count */
#define WI_WINDOWS_OPEN_FILES	8192

int								getrlimit(int, struct rlimit *);
int								setrlimit(int, const struct rlimit *);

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
int								setsid(void);
int								sethostname(const char *, size_t);
int								getdtablesize(void);
int								uname(struct utsname *);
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
