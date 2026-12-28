/* See include/wi-windows.h. */

#include "wi-windows.h"

#include <bcrypt.h>
#include <stdio.h>

#undef socket
#undef connect
#undef bind
#undef listen
#undef accept
#undef getsockname
#undef getpeername
#undef getsockopt
#undef setsockopt
#undef shutdown
#undef pollfd
#undef poll
#undef recvfrom
#undef sendto
#undef strerror

static const struct {
	int			windows_error;
	int			err;
	const char	*string;
} _wi_windows_errors[] = {
	{ WSAEACCES,			EACCES,				NULL },
	{ WSAEADDRINUSE,		EADDRINUSE,			"Address already in use" },
	{ WSAEADDRNOTAVAIL,		EADDRNOTAVAIL,		"Can't assign requested address" },
	{ WSAEAFNOSUPPORT,		EAFNOSUPPORT,		"Address family not supported by protocol family" },
	{ WSAEALREADY,			EALREADY,			"Operation already in progress" },
	{ WSAEBADF,				EBADF,				NULL },
	{ WSA_OPERATION_ABORTED,	EINTR,				NULL },
	{ WSAECONNABORTED,		ECONNABORTED,		"Software caused connection abort" },
	{ WSAECONNREFUSED,		ECONNREFUSED,		"Connection refused" },
	{ WSAECONNRESET,		ECONNRESET,			"Connection reset by peer" },
	{ WSAEDESTADDRREQ,		EDESTADDRREQ,		"Destination address required" },
	{ WSAEFAULT,			EFAULT,				NULL },
	{ WSAEHOSTUNREACH,		EHOSTUNREACH,		"No route to host" },
	{ WSAEINPROGRESS,		EINPROGRESS,		"Operation now in progress" },
	{ WSAEINTR,				EINTR,				NULL },
	{ WSAEINVAL,			EINVAL,				NULL },
	{ WSAEISCONN,			EISCONN,			"Socket is already connected" },
	{ WSAEMFILE,			EMFILE,				NULL },
	{ WSAEMSGSIZE,			EMSGSIZE,			"Message too long" },
	{ WSAENETDOWN,			ENETDOWN,			"Network is down" },
	{ WSAENETRESET,			ENETRESET,			"Network dropped connection on reset" },
	{ WSAENETUNREACH,		ENETUNREACH,		"Network is unreachable" },
	{ WSAENOBUFS,			ENOBUFS,			"No buffer space available" },
	{ WSAENOPROTOOPT,		ENOPROTOOPT,		"Protocol not available" },
	{ WSAENOTCONN,			ENOTCONN,			"Socket is not connected" },
	{ WSAENOTSOCK,			ENOTSOCK,			"Socket operation on non-socket" },
	{ WSAEOPNOTSUPP,		EOPNOTSUPP,			"Operation not supported on socket" },
	{ WSAEPROTONOSUPPORT,	EPROTONOSUPPORT,	"Protocol not supported" },
	{ WSAEPROTOTYPE,		EPROTOTYPE,			"Protocol wrong type for socket" },
	{ WSAESHUTDOWN,			EPIPE,				NULL },
	{ WSAETIMEDOUT,			ETIMEDOUT,			"Operation timed out" },
	{ WSAEWOULDBLOCK,		EAGAIN,				NULL },
};



int wi_windows_errno(int windows_error) {
	size_t		i;

	for(i = 0; i < sizeof(_wi_windows_errors) / sizeof(*_wi_windows_errors); i++) {
		if(_wi_windows_errors[i].windows_error == windows_error)
			return _wi_windows_errors[i].err;
	}

	return (windows_error == 0) ? 0 : EIO;
}



/* The C library only says "Unknown error" for the errors of sockets. */

char * wi_windows_strerror(int err) {
	size_t		i;

	for(i = 0; i < sizeof(_wi_windows_errors) / sizeof(*_wi_windows_errors); i++) {
		if(_wi_windows_errors[i].err == err && _wi_windows_errors[i].string)
			return (char *) _wi_windows_errors[i].string;
	}

	return strerror(err);
}



/* That of Windows is in the language of the system, but not in UTF-8. */

const char * wi_windows_gai_strerror(int err) {
	switch(err) {
		case EAI_AGAIN:		return "Temporary failure in name resolution";
		case EAI_BADFLAGS:	return "Invalid value for ai_flags";
		case EAI_FAIL:		return "Non-recoverable failure in name resolution";
		case EAI_FAMILY:	return "ai_family not supported";
		case EAI_MEMORY:	return "Memory allocation failure";
		case EAI_NONAME:	return "Name or service not known";
		case EAI_SERVICE:	return "Service not supported for this socket type";
		case EAI_SOCKTYPE:	return "Socket type not supported";
		default:			return "Unknown error in name resolution";
	}
}



/* Sockets */

void wi_windows_start_sockets(void) {
	WSADATA		data;

	if(WSAStartup(MAKEWORD(2, 2), &data) != 0)
		abort();
}



/* OpenSSL uses the functions of Windows directly, and leaves the error there. */

void wi_windows_clear_socket_error(void) {
	WSASetLastError(0);
}



void wi_windows_set_errno_from_socket(void) {
	errno = wi_windows_errno(WSAGetLastError());
}



static int _wi_windows_result(int result) {
	if(result == SOCKET_ERROR)
		wi_windows_set_errno_from_socket();

	return result;
}



int wi_windows_socket(int family, int type, int protocol) {
	SOCKET		sd;

	sd = WSASocketW(family, type, protocol, NULL, 0, WSA_FLAG_OVERLAPPED | WSA_FLAG_NO_HANDLE_INHERIT);

	if(sd == INVALID_SOCKET)
		wi_windows_set_errno_from_socket();

	return (int) sd;
}



/* Two connected sockets, for tests. */

int wi_windows_socketpair(int sds[2]) {
	struct sockaddr_in	address = { .sin_family = AF_INET, .sin_addr.s_addr = htonl(INADDR_LOOPBACK) };
	socklen_t			length = sizeof(address);
	int					sd, result = -1;

	sd		= wi_windows_socket(AF_INET, SOCK_STREAM, 0);
	sds[0]	= wi_windows_socket(AF_INET, SOCK_STREAM, 0);
	sds[1]	= -1;

	if(wi_windows_bind(sd, (struct sockaddr *) &address, length) == 0 && wi_windows_listen(sd, 1) == 0 &&
	   wi_windows_getsockname(sd, (struct sockaddr *) &address, &length) == 0 &&
	   wi_windows_connect(sds[0], (struct sockaddr *) &address, length) == 0) {
		sds[1] = wi_windows_accept(sd, NULL, NULL);
		result = (sds[1] < 0) ? -1 : 0;
	}

	closesocket(sd);

	return result;
}



int wi_windows_connect(int sd, const struct sockaddr *sa, socklen_t length) {
	int		result;

	result = _wi_windows_result(connect(sd, sa, length));

	if(result < 0 && errno == EAGAIN)
		errno = EINPROGRESS;

	return result;
}



int wi_windows_bind(int sd, const struct sockaddr *sa, socklen_t length) {
	return _wi_windows_result(bind(sd, sa, length));
}



int wi_windows_listen(int sd, int backlog) {
	return _wi_windows_result(listen(sd, backlog));
}



int wi_windows_accept(int sd, struct sockaddr *sa, socklen_t *length) {
	SOCKET		accepted_sd;

	accepted_sd = accept(sd, sa, length);

	if(accepted_sd == INVALID_SOCKET)
		wi_windows_set_errno_from_socket();

	return (int) accepted_sd;
}



int wi_windows_getsockname(int sd, struct sockaddr *sa, socklen_t *length) {
	return _wi_windows_result(getsockname(sd, sa, length));
}



int wi_windows_getpeername(int sd, struct sockaddr *sa, socklen_t *length) {
	return _wi_windows_result(getpeername(sd, sa, length));
}



int wi_windows_getsockopt(int sd, int level, int name, void *option, socklen_t *length) {
	struct timeval	*tv = option;
	DWORD			milliseconds;
	socklen_t		size = sizeof(milliseconds);
	int				result;

	if(level == SOL_SOCKET && (name == SO_RCVTIMEO || name == SO_SNDTIMEO)) {
		result = _wi_windows_result(getsockopt(sd, level, name, (char *) &milliseconds, &size));

		if(result == 0) {
			tv->tv_sec	= milliseconds / 1000;
			tv->tv_usec	= (milliseconds % 1000) * 1000;
		}

		return result;
	}

	result = _wi_windows_result(getsockopt(sd, level, name, option, length));

	/* the reason why a connection failed */
	if(result == 0 && level == SOL_SOCKET && name == SO_ERROR)
		*(int *) option = wi_windows_errno(*(int *) option);

	return result;
}



int wi_windows_setsockopt(int sd, int level, int name, const void *option, socklen_t length) {
	const struct timeval	*tv = option;
	DWORD					milliseconds;

	if(level == SOL_SOCKET && (name == SO_RCVTIMEO || name == SO_SNDTIMEO)) {
		milliseconds = tv->tv_sec * 1000 + tv->tv_usec / 1000;

		/* zero would be no limit */
		if(milliseconds == 0 && tv->tv_usec > 0)
			milliseconds = 1;

		return _wi_windows_result(setsockopt(sd, level, name, (const char *) &milliseconds, sizeof(milliseconds)));
	}

	/* A port with old connections can always be used again. With SO_REUSEADDR another program could take it over. */
	if(level == SOL_SOCKET && name == SO_REUSEADDR)
		name = SO_EXCLUSIVEADDRUSE;

	return _wi_windows_result(setsockopt(sd, level, name, option, length));
}



/* Unlike on other systems, threads that wait for the socket do not notice this by themselves. */

int wi_windows_shutdown(int sd, int how) {
	int		result;

	result = _wi_windows_result(shutdown(sd, how));

	if(how == SHUT_RDWR)
		wi_windows_cancel(sd);

	return result;
}



/* Ends what other threads wait for at this moment. */

void wi_windows_cancel(int sd) {
	CancelIoEx((HANDLE) (intptr_t) sd, NULL);
}



int wi_windows_closesocket(int sd) {
	return _wi_windows_result(closesocket(sd));
}



int wi_windows_set_blocking(int sd, int blocking) {
	u_long		nonblocking = !blocking;

	return _wi_windows_result(ioctlsocket(sd, FIONBIO, &nonblocking));
}



/* WSAPoll() fails without any socket, and has its own result for those that are left out. */

int wi_windows_poll(struct wi_windows_pollfd *fds, unsigned long count, int timeout) {
	WSAPOLLFD		*sockets;
	unsigned long	i, used = 0;
	int				result;

	sockets = malloc((count + 1) * sizeof(*sockets));

	if(!sockets) {
		errno = ENOMEM;

		return -1;
	}

	for(i = 0; i < count; i++) {
		fds[i].revents = 0;

		if(fds[i].fd >= 0) {
			sockets[used].fd		= fds[i].fd;
			sockets[used].events	= fds[i].events;
			sockets[used].revents	= 0;
			used++;
		}
	}

	if(used == 0) {
		Sleep((timeout < 0) ? INFINITE : (DWORD) timeout);
		result = 0;
	} else {
		result = _wi_windows_result(WSAPoll(sockets, used, timeout));
	}

	for(i = used = 0; result > 0 && i < count; i++) {
		if(fds[i].fd >= 0)
			fds[i].revents = sockets[used++].revents;
	}

	free(sockets);

	/* wi_windows_cancel() has ended the wait, there are no signals that could. Another wait would not notice that the
	   socket is shut down, but reading and writing do. */
	if(result < 0 && errno == EINTR && count == 1) {
		fds[0].revents = POLLHUP;
		result = 1;
	}

	return result;
}



ssize_t wi_windows_recv(int sd, void *buffer, size_t length) {
	return _wi_windows_result(recv(sd, buffer, (length < INT_MAX) ? (int) length : INT_MAX, 0));
}



ssize_t wi_windows_send(int sd, const void *buffer, size_t length) {
	return _wi_windows_result(send(sd, buffer, (length < INT_MAX) ? (int) length : INT_MAX, 0));
}



ssize_t wi_windows_recvfrom(int sd, void *buffer, size_t length, int flags, struct sockaddr *sa, socklen_t *sa_length) {
	return _wi_windows_result(recvfrom(sd, buffer, (length < INT_MAX) ? (int) length : INT_MAX, flags, sa, sa_length));
}



ssize_t wi_windows_sendto(int sd, const void *buffer, size_t length, int flags, const struct sockaddr *sa, socklen_t sa_length) {
	return _wi_windows_result(sendto(sd, buffer, (length < INT_MAX) ? (int) length : INT_MAX, flags, sa, sa_length));
}



/* The C library */

/* Keys depend on these bytes, so there is no weaker fallback. */

void arc4random_buf(void *buffer, size_t length) {
	unsigned char	*bytes = buffer;
	ULONG			count;

	while(length > 0) {
		count = (length < ULONG_MAX) ? (ULONG) length : ULONG_MAX;

		if(BCryptGenRandom(NULL, bytes, count, BCRYPT_USE_SYSTEM_PREFERRED_RNG) != 0)
			abort();

		bytes += count;
		length -= count;
	}
}



int setenv(const char *name, const char *value, int overwrite) {
	if(!overwrite && getenv(name))
		return 0;

	return (_putenv_s(name, value) == 0) ? 0 : -1;
}



int unsetenv(const char *name) {
	return setenv(name, "", 1);
}



/* No date in a text can be read yet. The client does not need it. */

char * strptime(const char *string, const char *format, struct tm *tm) {
	return NULL;
}



/* What only fails */

static int _wi_windows_unsupported(void) {
	errno = ENOSYS;

	return -1;
}

uid_t getuid(void) { return 0; }
uid_t geteuid(void) { return 0; }
gid_t getgid(void) { return 0; }
gid_t getegid(void) { return 0; }
int setuid(uid_t uid) { return _wi_windows_unsupported(); }
int setgid(gid_t gid) { return _wi_windows_unsupported(); }
int setgroups(int count, const gid_t *gids) { return _wi_windows_unsupported(); }
int initgroups(const char *name, gid_t gid) { return _wi_windows_unsupported(); }
struct passwd * getpwnam(const char *name) { return NULL; }
struct passwd * getpwuid(uid_t uid) { return NULL; }
int getpwnam_r(const char *name, struct passwd *user, char *buffer, size_t length, struct passwd **result) { *result = NULL; return ENOSYS; }
int getpwuid_r(uid_t uid, struct passwd *user, char *buffer, size_t length, struct passwd **result) { *result = NULL; return ENOSYS; }
struct group * getgrnam(const char *name) { return NULL; }
struct group * getgrgid(gid_t gid) { return NULL; }
int chown(const char *path, uid_t uid, gid_t gid) { return _wi_windows_unsupported(); }
int fchown(int fd, uid_t uid, gid_t gid) { return _wi_windows_unsupported(); }
int fchdir(int fd) { return _wi_windows_unsupported(); }
int fork(void) { return _wi_windows_unsupported(); }
int kill(int pid, int signal) { return _wi_windows_unsupported(); }
int link(const char *path1, const char *path2) { return _wi_windows_unsupported(); }
int symlink(const char *path1, const char *path2) { return _wi_windows_unsupported(); }
ssize_t readlink(const char *path, char *buffer, size_t length) { return _wi_windows_unsupported(); }
int setsid(void) { return _wi_windows_unsupported(); }
int waitpid(int pid, int *status, int options) { return _wi_windows_unsupported(); }
int sethostname(const char *name, size_t length) { return _wi_windows_unsupported(); }
int getdtablesize(void) { return _getmaxstdio(); }
int statvfs(const char *path, struct statvfs *sb) { return _wi_windows_unsupported(); }
void openlog(const char *name, int options, int facility) {}
void syslog(int priority, const char *format, ...) {}
void closelog(void) {}

int uname(struct utsname *name) {
	strcpy(name->sysname, "Windows");
	strcpy(name->release, "");
	strcpy(name->machine, "x86_64");

	return 0;
}
