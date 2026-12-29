/* See include/wi-windows.h. */

#include "wi-windows.h"

#include <bcrypt.h>
#include <lmcons.h>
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
#undef signal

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

static struct passwd		_wi_windows_user;
static struct group			_wi_windows_group;

static void					_wi_windows_find_user(void);


void wi_windows_start_sockets(void) {
	WSADATA		data;

	_wi_windows_find_user();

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



/* Which sockets are shut down, one bit for each: their numbers are small and multiples of four. The lock is also held while a
   socket is shut down or closed, as another one could get its number in between. */

static SRWLOCK			_wi_windows_shut_lock = SRWLOCK_INIT;
static unsigned char	*_wi_windows_shut;
static size_t			_wi_windows_shut_size;

static void _wi_windows_set_shut(int sd, int is_shut) {
	unsigned char	*shut, bit;
	size_t			byte, size;

	if(sd < 0)
		return;

	byte	= (size_t) sd / 32;
	bit		= (unsigned char) (1 << (sd / 4 % 8));

	if(is_shut && byte >= _wi_windows_shut_size) {
		size = byte + 256;
		shut = realloc(_wi_windows_shut, size);

		if(shut) {
			memset(shut + _wi_windows_shut_size, 0, size - _wi_windows_shut_size);
			_wi_windows_shut		= shut;
			_wi_windows_shut_size	= size;
		}
	}

	if(byte < _wi_windows_shut_size)
		_wi_windows_shut[byte] = (unsigned char) (is_shut ? (_wi_windows_shut[byte] | bit) : (_wi_windows_shut[byte] & ~bit));
}



static int _wi_windows_is_shut(int sd) {
	size_t		byte = (size_t) sd / 32;
	int			is_shut;

	AcquireSRWLockShared(&_wi_windows_shut_lock);
	is_shut = (byte < _wi_windows_shut_size && (_wi_windows_shut[byte] >> (sd / 4 % 8) & 1));
	ReleaseSRWLockShared(&_wi_windows_shut_lock);

	return is_shut;
}



/* Unlike on other systems, threads that wait for the socket do not notice this by themselves, nor do those that wait later. */

int wi_windows_shutdown(int sd, int how) {
	int		result;

	AcquireSRWLockExclusive(&_wi_windows_shut_lock);

	result = _wi_windows_result(shutdown(sd, how));

	if(how == SHUT_RDWR && result == 0)
		_wi_windows_set_shut(sd, 1);

	ReleaseSRWLockExclusive(&_wi_windows_shut_lock);

	if(how == SHUT_RDWR)
		wi_windows_cancel(sd);

	return result;
}



/* Ends what other threads wait for at this moment. */

void wi_windows_cancel(int sd) {
	CancelIoEx((HANDLE) (intptr_t) sd, NULL);
}



int wi_windows_closesocket(int sd) {
	int		result;

	AcquireSRWLockExclusive(&_wi_windows_shut_lock);

	result = _wi_windows_result(closesocket(sd));
	_wi_windows_set_shut(sd, 0);

	ReleaseSRWLockExclusive(&_wi_windows_shut_lock);

	return result;
}



int wi_windows_set_blocking(int sd, int blocking) {
	u_long		nonblocking = !blocking;

	return _wi_windows_result(ioctlsocket(sd, FIONBIO, &nonblocking));
}



/* WSAPoll() fails without any socket, and has its own result for those that are left out. */

int wi_windows_poll(struct wi_windows_pollfd *fds, unsigned long count, int timeout) {
	WSAPOLLFD		*sockets;
	unsigned long	i, used = 0;
	int				result, shut = 0;

	for(i = 0; i < count; i++) {
		fds[i].revents = (fds[i].fd >= 0 && _wi_windows_is_shut(fds[i].fd)) ? POLLHUP : 0;
		shut += (fds[i].revents != 0);
	}

	if(shut > 0)
		return shut;

	sockets = malloc((count + 1) * sizeof(*sockets));

	if(!sockets) {
		errno = ENOMEM;

		return -1;
	}

	for(i = 0; i < count; i++) {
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

	/* wi_windows_cancel() has ended the wait, there are no signals that could */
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



void * memmem(const void *data, size_t length, const void *other, size_t other_length) {
	const char		*p = data, *end;

	if(other_length == 0)
		return (void *) data;

	if(other_length > length)
		return NULL;

	end = p + length - other_length + 1;

	while((p = memchr(p, *(const char *) other, end - p))) {
		if(memcmp(p, other, other_length) == 0)
			return (void *) p;

		if(++p == end)
			break;
	}

	return NULL;
}



char * strsep(char **string, const char *separators) {
	char		*start = *string;

	if(start) {
		*string = strpbrk(start, separators);

		if(*string)
			*(*string)++ = '\0';
	}

	return start;
}



/* The functions of the C library fail before 1970, and strftime() ends the program after the year 9999. As the days of the
   week are the same every 400 years, a time from then has the same date in another year. */

static struct tm * _wi_windows_break_down_time(time_t clock, struct tm *tm, errno_t (*function)(struct tm *, const time_t *)) {
	const time_t	period = 146097LL * 86400, first = -62135596800LL, last = 253402214399LL;
	int				periods = 0;

	clock = (clock < first) ? first : (clock > last) ? last : clock;

	/* also not in the first day, where a time zone could lead to a time before; at the other end, the last day is missing */
	while(clock < 86400) {
		clock += period;
		periods--;
	}

	while(clock >= 86400 + period) {
		clock -= period;
		periods++;
	}

	if(function(tm, &clock) != 0)
		return NULL;

	tm->tm_year += 400 * periods;

	return tm;
}



struct tm * wi_windows_localtime_r(const time_t *clock, struct tm *tm) {
	return _wi_windows_break_down_time(*clock, tm, localtime_s);
}



struct tm * wi_windows_gmtime_r(const time_t *clock, struct tm *tm) {
	return _wi_windows_break_down_time(*clock, tm, gmtime_s);
}



static const char * _wi_windows_read_number(const char *string, int digits, int minimum, int maximum, int *number) {
	int		i;

	*number = 0;

	for(i = 0; i < digits; i++) {
		if(string[i] < '0' || string[i] > '9')
			return NULL;

		*number = *number * 10 + string[i] - '0';
	}

	return (*number >= minimum && *number <= maximum) ? string + digits : NULL;
}



/* Only numbers, which is all that libwired reads. "struct tm" has no time zone here, so the time becomes the one in UTC,
   and minutes and hours can be outside of their range until timegm() is called. */

char * strptime(const char *string, const char *format, struct tm *tm) {
	int		number, hours, minutes, sign;

	for(; *format; format++) {
		if(*format != '%') {
			if(*string++ != *format)
				return NULL;

			continue;
		}

		switch(*++format) {
			case 'Y':	string = _wi_windows_read_number(string, 4, 0, 9999, &number);	tm->tm_year = number - 1900;	break;
			case 'm':	string = _wi_windows_read_number(string, 2, 1, 12, &number);	tm->tm_mon = number - 1;		break;
			case 'd':	string = _wi_windows_read_number(string, 2, 1, 31, &tm->tm_mday);								break;
			case 'H':	string = _wi_windows_read_number(string, 2, 0, 23, &tm->tm_hour);								break;
			case 'M':	string = _wi_windows_read_number(string, 2, 0, 59, &tm->tm_min);								break;
			case 'S':	string = _wi_windows_read_number(string, 2, 0, 60, &tm->tm_sec);								break;

			case 'z':
				if(*string != '+' && *string != '-')
					return NULL;

				sign	= (*string++ == '-') ? -1 : 1;
				string	= _wi_windows_read_number(string, 2, 0, 23, &hours);

				if(string)
					string = _wi_windows_read_number(string, 2, 0, 59, &minutes);

				if(string) {
					tm->tm_hour	-= sign * hours;
					tm->tm_min	-= sign * minutes;
				}
				break;

			default:
				return NULL;
		}

		if(!string)
			return NULL;
	}

	return (char *) string;
}



/* Signals */

#define _WI_WINDOWS_SIGNALS_MAX		16

static struct {
	int			signal;
	HANDLE		event;
} _wi_windows_signals[_WI_WINDOWS_SIGNALS_MAX];

static int			_wi_windows_signals_count;
static SRWLOCK		_wi_windows_signals_lock = SRWLOCK_INIT;


static int _wi_windows_raise(int signal) {
	int		i, raised = 0;

	AcquireSRWLockShared(&_wi_windows_signals_lock);

	for(i = 0; i < _wi_windows_signals_count; i++) {
		if(_wi_windows_signals[i].signal == signal)
			raised = SetEvent(_wi_windows_signals[i].event);
	}

	ReleaseSRWLockShared(&_wi_windows_signals_lock);

	return raised;
}



/* Runs in a thread of its own. When it returns, Windows ends the process unless it was only Ctrl+C. */

static BOOL WINAPI _wi_windows_console_event(DWORD type) {
	if(type == CTRL_C_EVENT || type == CTRL_BREAK_EVENT)
		return _wi_windows_raise(SIGINT);

	if(!_wi_windows_raise(SIGTERM))
		return FALSE;

	Sleep(INFINITE);

	return TRUE;
}



/* Others set the event "Global\libwired-<process>-<number of the signal>". Only the same user and administrators may. */

void wi_windows_receive_signals(const int *signals, int count) {
	wchar_t		name[64];
	HANDLE		event;
	int			i, j;

	AcquireSRWLockExclusive(&_wi_windows_signals_lock);

	for(i = 0; i < count; i++) {
		for(j = 0; j < _wi_windows_signals_count && _wi_windows_signals[j].signal != signals[i]; j++)
			;

		if(j < _wi_windows_signals_count || j == _WI_WINDOWS_SIGNALS_MAX)
			continue;

		swprintf(name, sizeof(name) / sizeof(*name), L"Global\\libwired-%lu-%d", GetCurrentProcessId(), signals[i]);
		event = CreateEventW(NULL, FALSE, FALSE, name);

		/* somebody else has made it */
		if(event && GetLastError() == ERROR_ALREADY_EXISTS) {
			CloseHandle(event);
			event = NULL;
		}

		if(!event)
			event = CreateEventW(NULL, FALSE, FALSE, NULL);

		if(!event)
			abort();

		_wi_windows_signals[j].signal	= signals[i];
		_wi_windows_signals[j].event	= event;

		if(_wi_windows_signals_count++ == 0)
			SetConsoleCtrlHandler(_wi_windows_console_event, TRUE);
	}

	ReleaseSRWLockExclusive(&_wi_windows_signals_lock);
}



int wi_windows_wait_for_signals(const int *signals, int count) {
	HANDLE		events[_WI_WINDOWS_SIGNALS_MAX];
	int			numbers[_WI_WINDOWS_SIGNALS_MAX], i, j, used = 0;
	DWORD		result;

	wi_windows_receive_signals(signals, count);

	AcquireSRWLockShared(&_wi_windows_signals_lock);

	for(i = 0; i < _wi_windows_signals_count; i++) {
		for(j = 0; j < count; j++) {
			if(_wi_windows_signals[i].signal == signals[j]) {
				numbers[used]	= signals[j];
				events[used++]	= _wi_windows_signals[i].event;
			}
		}
	}

	ReleaseSRWLockShared(&_wi_windows_signals_lock);

	result = WaitForMultipleObjects(used, events, FALSE, INFINITE);

	if(result >= WAIT_OBJECT_0 + used)
		abort();

	return numbers[result - WAIT_OBJECT_0];
}



/* The C library ends the process for one that it does not know. */

void (*wi_windows_signal(int number, void (*handler)(int)))(int) {
	switch(number) {
		case SIGABRT:
		case SIGFPE:
		case SIGILL:
		case SIGINT:
		case SIGSEGV:
		case SIGTERM:
			return signal(number, handler);

		default:
			errno = EINVAL;

			return SIG_ERR;
	}
}



/* What only fails */

static int _wi_windows_unsupported(void) {
	errno = ENOSYS;

	return -1;
}

/* never 0, which would be the administrator */
uid_t getuid(void) { return 1; }
uid_t geteuid(void) { return 1; }
gid_t getgid(void) { return 1; }
gid_t getegid(void) { return 1; }
int setuid(uid_t uid) { return _wi_windows_unsupported(); }
int setgid(gid_t gid) { return _wi_windows_unsupported(); }
int setgroups(int count, const gid_t *gids) { return _wi_windows_unsupported(); }
int initgroups(const char *name, gid_t gid) { return _wi_windows_unsupported(); }

/* There is only the user that runs the program, whatever is asked for: settings from another system name one of there. */

static void _wi_windows_find_user(void) {
	static char		name[3 * UNLEN + 1], folder[3 * UNLEN + 1];
	wchar_t			wide[UNLEN + 1];
	char			*path;
	DWORD			length = UNLEN + 1;

	if(!GetUserNameW(wide, &length) || WideCharToMultiByte(CP_UTF8, 0, wide, -1, name, sizeof(name), NULL, NULL) == 0)
		strcpy(name, "unknown");

	length = GetEnvironmentVariableW(L"USERPROFILE", wide, UNLEN + 1);

	if(length > 0 && length <= UNLEN)
		WideCharToMultiByte(CP_UTF8, 0, wide, -1, folder, sizeof(folder), NULL, NULL);

	path = wi_windows_path_from_native(folder);

	_wi_windows_user.pw_name	= name;
	_wi_windows_user.pw_dir		= path ? path : folder;
	_wi_windows_user.pw_uid		= getuid();
	_wi_windows_user.pw_gid		= getgid();
	_wi_windows_group.gr_name	= name;
	_wi_windows_group.gr_gid	= getgid();
}

struct passwd * getpwnam(const char *name) { return &_wi_windows_user; }
struct passwd * getpwuid(uid_t uid) { return &_wi_windows_user; }
struct group * getgrnam(const char *name) { return &_wi_windows_group; }
struct group * getgrgid(gid_t gid) { return &_wi_windows_group; }

/* This one is only used for folders of users, so here the name matters. */

int getpwnam_r(const char *name, struct passwd *user, char *buffer, size_t length, struct passwd **result) {
	*user	= _wi_windows_user;
	*result	= (_stricmp(name, user->pw_name) == 0) ? user : NULL;

	return 0;
}
int getpwuid_r(uid_t uid, struct passwd *user, char *buffer, size_t length, struct passwd **result) { *user = _wi_windows_user; *result = user; return 0; }
int getrlimit(int resource, struct rlimit *limit) {
	limit->rlim_cur = limit->rlim_max = WI_WINDOWS_OPEN_FILES;

	return 0;
}

int setrlimit(int resource, const struct rlimit *limit) { return _wi_windows_unsupported(); }

/* there is nobody else that a file could belong to */
int chown(const char *path, uid_t uid, gid_t gid) { return 0; }
int fchown(int fd, uid_t uid, gid_t gid) { return 0; }
int fchdir(int fd) { return _wi_windows_unsupported(); }
int fork(void) { return _wi_windows_unsupported(); }
int kill(int pid, int signal) { return _wi_windows_unsupported(); }
int setsid(void) { return _wi_windows_unsupported(); }
int waitpid(int pid, int *status, int options) { return _wi_windows_unsupported(); }
int sethostname(const char *name, size_t length) { return _wi_windows_unsupported(); }
int getdtablesize(void) { return _getmaxstdio(); }
void openlog(const char *name, int options, int facility) {}
void syslog(int priority, const char *format, ...) {}
void closelog(void) {}

int uname(struct utsname *name) {
	OSVERSIONINFOW		version = { .dwOSVersionInfoSize = sizeof(version) };
	LONG				(WINAPI *get_version)(OSVERSIONINFOW *);

	/* GetVersionEx() only tells programs with a manifest the truth */
	get_version = (void *) GetProcAddress(GetModuleHandleW(L"ntdll.dll"), "RtlGetVersion");

	if(!get_version || get_version(&version) != 0)
		version.dwMajorVersion = 10;

	strcpy(name->sysname, "Windows");
	snprintf(name->release, sizeof(name->release), "%lu.%lu.%lu", version.dwMajorVersion, version.dwMinorVersion, version.dwBuildNumber);
	strcpy(name->machine, "x86_64");

	return 0;
}
