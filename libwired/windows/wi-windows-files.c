/* Files as POSIX has them, see include/wi-windows.h.

   Paths are in UTF-8 with slashes, also those with a drive: "/C:/folder/file". Every other path is relative to the
   working directory. This way, nothing that a client adds to a path can ever name another drive.

   Names may contain what Windows does not allow. Such a character is stored as another one from the private use area,
   0xF000 above it, and turned back when names are read. SMB and Cygwin do the same. Control characters are not turned back:
   anybody can choose a name with their stand-ins, and in what the server sends they separate messages. */

#include "wi-windows.h"

#include <aclapi.h>
#include <ctype.h>
#include <sddl.h>
#include <stdint.h>
#include <wchar.h>
#include <winioctl.h>

#define _WI_WINDOWS_STAND_IN			0xF000
#define _WI_WINDOWS_NAME_MAX			255
#define _WI_WINDOWS_PATH_MAX			32000
#define _WI_WINDOWS_PREFIX				L"\\\\?\\"
#define _WI_WINDOWS_PREFIX_LENGTH		4

/* how often something is tried again that another program, such as a virus scanner, has open at the moment */
#define _WI_WINDOWS_ATTEMPTS			50
#define _WI_WINDOWS_ATTEMPT_INTERVAL	10

/* only the user, the system and administrators; what is created in a folder inherits that. The user is not the owner of the
   file if the process has the rights of an administrator, and could not read it later without them. */
#define _WI_WINDOWS_PRIVATE_ACL			L"D:P(A;;FA;;;%ls)(A;;FA;;;SY)(A;;FA;;;BA)"
#define _WI_WINDOWS_PRIVATE_FOLDER_ACL	L"D:P(A;OICI;FA;;;%ls)(A;OICI;FA;;;SY)(A;OICI;FA;;;BA)"

#define _WI_WINDOWS_SHARE_ALL			(FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE)

/* from winbase.h and ntifs.h, which not every version of MinGW has */
#define _WI_WINDOWS_DISPOSITION_EX		((FILE_INFO_BY_HANDLE_CLASS) 21)
#define _WI_WINDOWS_RENAME_EX			((FILE_INFO_BY_HANDLE_CLASS) 22)
#define _WI_WINDOWS_DISPOSITION_FLAGS	(0x01 | 0x02 | 0x10)	/* delete, POSIX semantics, ignore read-only */
#define _WI_WINDOWS_RENAME_REPLACE		0x01
#define _WI_WINDOWS_RENAME_FLAGS		(0x02 | 0x40)			/* POSIX semantics, ignore read-only */

/* STATUS_DELETE_PENDING, which GetLastError() does not tell from missing rights */
#define _WI_WINDOWS_DELETE_PENDING		((LONG) 0xC0000056)

typedef struct {
	DWORD			flags;
	HANDLE			root;
	DWORD			length;
	WCHAR			name[1];
} _wi_windows_rename_info_t;

typedef struct {
	DWORD			tag;
	WORD			length;
	WORD			reserved;
	WORD			substitute_offset;
	WORD			substitute_length;
	WORD			print_offset;
	WORD			print_length;
	/* a symbolic link has flags before the names, a junction has not */
	WCHAR			names[1];
} _wi_windows_reparse_data_t;

struct wi_windows_dir {
	HANDLE					handle;
	WIN32_FIND_DATAW		data;
	int						has_data;
	struct wi_windows_dirent	entry;
};


static SRWLOCK				_wi_windows_folder_lock = SRWLOCK_INIT;
static wchar_t				*_wi_windows_folder;


static int _wi_windows_fail(DWORD windows_error) {
	switch(windows_error) {
		case ERROR_FILE_NOT_FOUND:
		case ERROR_PATH_NOT_FOUND:
		case ERROR_INVALID_NAME:
		case ERROR_BAD_PATHNAME:
		case ERROR_INVALID_DRIVE:
		case ERROR_BAD_NETPATH:
		case ERROR_BAD_NET_NAME:		errno = ENOENT;			break;
		case ERROR_NOT_READY:			errno = ENXIO;			break;
		case ERROR_FILE_EXISTS:
		case ERROR_ALREADY_EXISTS:		errno = EEXIST;			break;
		case ERROR_ACCESS_DENIED:
		case ERROR_CANNOT_MAKE:
		case ERROR_CURRENT_DIRECTORY:	errno = EACCES;			break;
		case ERROR_PRIVILEGE_NOT_HELD:	errno = EPERM;			break;
		case ERROR_SHARING_VIOLATION:
		case ERROR_LOCK_VIOLATION:
		case ERROR_DELETE_PENDING:
		case ERROR_BUSY:				errno = EBUSY;			break;
		case ERROR_WRITE_PROTECT:		errno = EROFS;			break;
		case ERROR_NOT_SAME_DEVICE:		errno = EXDEV;			break;
		case ERROR_DIR_NOT_EMPTY:		errno = ENOTEMPTY;		break;
		case ERROR_DIRECTORY:			errno = ENOTDIR;		break;
		case ERROR_FILENAME_EXCED_RANGE:	errno = ENAMETOOLONG;	break;
		case ERROR_TOO_MANY_OPEN_FILES:	errno = EMFILE;			break;
		case ERROR_NOT_ENOUGH_MEMORY:
		case ERROR_OUTOFMEMORY:			errno = ENOMEM;			break;
		case ERROR_HANDLE_DISK_FULL:
		case ERROR_DISK_FULL:
		case ERROR_DISK_QUOTA_EXCEEDED:	errno = ENOSPC;			break;
		case ERROR_INVALID_HANDLE:		errno = EBADF;			break;
		case ERROR_INVALID_PARAMETER:	errno = EINVAL;			break;
		case ERROR_NOT_SUPPORTED:
		case ERROR_INVALID_FUNCTION:	errno = ENOTSUP;		break;
		case ERROR_CANT_RESOLVE_FILENAME:
		case ERROR_STOPPED_ON_SYMLINK:	errno = ELOOP;			break;
		case ERROR_NO_UNICODE_TRANSLATION:	errno = EILSEQ;		break;
		default:						errno = EIO;			break;
	}

	return -1;
}



static LONG _wi_windows_last_status(void) {
	static LONG		(NTAPI *get_status)(void);

	if(!get_status)
		get_status = (void *) GetProcAddress(GetModuleHandleW(L"ntdll.dll"), "RtlGetLastNtStatus");

	return get_status ? get_status() : 0;
}



/* What is just being deleted still exists for a moment, on some disks until nobody has it open any more. It only matters to
   somebody who wants to create something with that name. */

static void _wi_windows_check_deletion(int creates) {
	if(GetLastError() == ERROR_ACCESS_DENIED && _wi_windows_last_status() == _WI_WINDOWS_DELETE_PENDING)
		SetLastError(creates ? ERROR_SHARING_VIOLATION : ERROR_PATH_NOT_FOUND);
}



static int _wi_windows_is_busy(int attempt) {
	DWORD		windows_error = GetLastError();

	if((windows_error != ERROR_SHARING_VIOLATION && windows_error != ERROR_LOCK_VIOLATION) || attempt >= _WI_WINDOWS_ATTEMPTS)
		return 0;

	Sleep(_WI_WINDOWS_ATTEMPT_INTERVAL);

	return 1;
}



#pragma mark -

/* Names of devices such as CON and COM1, also with an extension. Returns the index of the last character of that part. */

static int _wi_windows_reserved_index(const wchar_t *name, int length) {
	static const wchar_t	*names[] = { L"CON", L"PRN", L"AUX", L"NUL", L"CONIN$", L"CONOUT$" };
	wchar_t					last;
	int						end;
	size_t					i;

	for(end = 0; end < length && name[end] != L'.'; end++)
		;

	while(end > 0 && name[end - 1] == L' ')
		end--;

	for(i = 0; i < sizeof(names) / sizeof(*names); i++) {
		if(CompareStringOrdinal(name, end, names[i], -1, TRUE) == CSTR_EQUAL)
			return end - 1;
	}

	if(end == 4 && (CompareStringOrdinal(name, 3, L"COM", 3, TRUE) == CSTR_EQUAL ||
					CompareStringOrdinal(name, 3, L"LPT", 3, TRUE) == CSTR_EQUAL)) {
		last = name[3];

		/* also the superscript digits of Latin 1 */
		if((last >= L'0' && last <= L'9') || last == 0xB9 || last == 0xB2 || last == 0xB3)
			return 3;
	}

	return -1;
}



/* In place, the length stays the same. Returns 1 if only programs would have trouble with the name, but a disk can have it. */

static int _wi_windows_encode_name(wchar_t *name, int length) {
	int		i, is_possible = 1, is_changed = 0;

	for(i = 0; i < length; i++) {
		if(name[i] < 32 || wcschr(L"<>:\"|?*\\", name[i])) {
			name[i] += _WI_WINDOWS_STAND_IN;
			is_possible = 0;
		}
	}

	if(length > 0 && (name[length - 1] == L'.' || name[length - 1] == L' ')) {
		name[length - 1] += _WI_WINDOWS_STAND_IN;
		is_changed = 1;
	}

	i = _wi_windows_reserved_index(name, length);

	if(i >= 0) {
		name[i] += _WI_WINDOWS_STAND_IN;
		is_changed = 1;
	}

	return is_possible && is_changed;
}



/* A name that would not lead back to the same file stays as it is. One with real control characters, which only other systems can
   write on a disk, is an error. */

static int _wi_windows_decode_name(const wchar_t *name, char *string, int size) {
	wchar_t		decoded[_WI_WINDOWS_NAME_MAX + 1], encoded[_WI_WINDOWS_NAME_MAX + 1], first;
	int			i, length, changed = 0;

	length	= (int) wcslen(name);
	/* the icon of a folder on the Mac is the only file whose name has such a character for good reason */
	first	= (wcscmp(name, L"Icon\xF00D") == 0) ? L'\r' : L' ';

	for(i = 0; i < length; i++) {
		if(name[i] < 32) {
			SetLastError(ERROR_NO_UNICODE_TRANSLATION);

			return -1;
		}
	}

	if(length <= _WI_WINDOWS_NAME_MAX) {
		for(i = 0; i <= length; i++) {
			decoded[i] = name[i];

			if(name[i] >= _WI_WINDOWS_STAND_IN + first && name[i] < _WI_WINDOWS_STAND_IN + 0x7F && name[i] != _WI_WINDOWS_STAND_IN + L'/') {
				decoded[i] -= _WI_WINDOWS_STAND_IN;
				changed = 1;
			}
		}

		if(changed) {
			wmemcpy(encoded, decoded, length + 1);
			_wi_windows_encode_name(encoded, length);

			/* a file must never look like the folder itself or the one above */
			if(wmemcmp(encoded, name, length) == 0 && wcscmp(decoded, L".") != 0 && wcscmp(decoded, L"..") != 0)
				name = decoded;
		}
	}

	length = WideCharToMultiByte(CP_UTF8, WC_ERR_INVALID_CHARS, name, -1, string, size, NULL, NULL);

	return (length > 0) ? length - 1 : -1;
}



/* Files can have a second name such as WIRED~1, which would get around everything that is decided by name. */

static int _wi_windows_is_short_name(const wchar_t *path, const wchar_t *name) {
	WIN32_FIND_DATAW	data;
	HANDLE				handle;
	const wchar_t		*tilde;

	tilde = wcschr(name, L'~');

	if(!tilde || wcslen(name) > 12)
		return 0;

	handle = FindFirstFileExW(path, FindExInfoBasic, &data, FindExSearchNameMatch, NULL, 0);

	/* one that can't be looked up, for example in a folder without the right to list it, could be such a name */
	if(handle == INVALID_HANDLE_VALUE)
		return (GetLastError() != ERROR_FILE_NOT_FOUND && GetLastError() != ERROR_PATH_NOT_FOUND);

	FindClose(handle);

	return (CompareStringOrdinal(data.cFileName, -1, name, -1, TRUE) != CSTR_EQUAL);
}



/* Whether a file really has this name. Some disks leave out a dot at the end, and would find another file. */

static int _wi_windows_has_name(const wchar_t *path, const wchar_t *name) {
	WIN32_FIND_DATAW	data;
	HANDLE				handle;

	handle = FindFirstFileExW(path, FindExInfoBasic, &data, FindExSearchNameMatch, NULL, 0);

	if(handle == INVALID_HANDLE_VALUE)
		return 0;

	FindClose(handle);

	return (CompareStringOrdinal(data.cFileName, -1, name, -1, TRUE) == CSTR_EQUAL);
}



static wchar_t * _wi_windows_working_directory(void) {
	wchar_t		buffer[MAX_PATH + 1], *path = NULL;
	DWORD		length;

	AcquireSRWLockShared(&_wi_windows_folder_lock);

	if(_wi_windows_folder)
		path = _wcsdup(_wi_windows_folder);

	ReleaseSRWLockShared(&_wi_windows_folder_lock);

	if(path)
		return path;

	length = GetCurrentDirectoryW(MAX_PATH + 1, buffer);

	if(length == 0 || length > MAX_PATH || buffer[1] != L':') {
		errno = ENOENT;

		return NULL;
	}

	path = malloc((_WI_WINDOWS_PREFIX_LENGTH + length + 1) * sizeof(wchar_t));

	if(path) {
		wcscpy(path, _WI_WINDOWS_PREFIX);
		wcscat(path, buffer);
	}

	return path;
}



/* The path for the functions of Windows, to be freed. "\\?\" allows long ones and turns off all other special meanings. */

static wchar_t * _wi_windows_path(const char *string) {
	wchar_t		*relative, *path, *folder, *p, *name, encoded[_WI_WINDOWS_NAME_MAX];
	size_t		length, root;
	int			relative_length, name_length;

	if(!*string) {
		errno = ENOENT;

		return NULL;
	}

	relative_length = MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, string, -1, NULL, 0);

	if(relative_length <= 0 || relative_length > _WI_WINDOWS_PATH_MAX) {
		errno = (relative_length <= 0) ? EILSEQ : ENAMETOOLONG;

		return NULL;
	}

	relative = malloc(relative_length * sizeof(wchar_t));

	if(!relative)
		return NULL;

	MultiByteToWideChar(CP_UTF8, 0, string, -1, relative, relative_length);

	p = relative;

	if(*p == L'/') {
		while(*p == L'/')
			p++;

		if(!((*p >= L'A' && *p <= L'Z') || (*p >= L'a' && *p <= L'z')) || p[1] != L':' || (p[2] && p[2] != L'/')) {
			free(relative);
			errno = ENOENT;

			return NULL;
		}

		folder = NULL;
	} else {
		folder = _wi_windows_working_directory();

		if(!folder) {
			free(relative);

			return NULL;
		}
	}

	path = malloc((_WI_WINDOWS_PREFIX_LENGTH + 4 + (folder ? wcslen(folder) + 1 : 0) + relative_length + 1) * sizeof(wchar_t));

	if(!path)
		goto error;

	/* without the backslash at the end, which only the folder of a drive has */
	root = _WI_WINDOWS_PREFIX_LENGTH + 2;

	if(folder) {
		wcscpy(path, folder);
	} else {
		wcscpy(path, _WI_WINDOWS_PREFIX);
		wcsncat(path, p, 2);
		p += 2;
	}

	length = wcslen(path);

	if(path[length - 1] == L'\\')
		path[--length] = L'\0';

	while(*p) {
		if(*p == L'/') {
			p++;
			continue;
		}

		for(name = p; *p && *p != L'/'; p++)
			;

		name_length = (int) (p - name);

		if(name_length == 1 && name[0] == L'.')
			continue;

		if(name_length == 2 && name[0] == L'.' && name[1] == L'.') {
			while(length > root && path[--length] != L'\\')
				;

			path[length] = L'\0';
			continue;
		}

		if(name_length > _WI_WINDOWS_NAME_MAX || length + 1 + name_length > _WI_WINDOWS_PATH_MAX) {
			errno = ENAMETOOLONG;
			goto error;
		}

		path[length++] = L'\\';
		wmemcpy(path + length, name, name_length);
		path[length + name_length] = L'\0';

		/* another program can have created a file with a name such as "CON", which is listed with that name */
		if(_wi_windows_encode_name(path + length, name_length)) {
			wmemcpy(encoded, path + length, name_length);
			wmemcpy(path + length, name, name_length);

			if(!_wi_windows_has_name(path, path + length))
				wmemcpy(path + length, encoded, name_length);
		}

		if(_wi_windows_is_short_name(path, path + length)) {
			errno = ENOENT;
			goto error;
		}

		length += name_length;
	}

	if(length == root)
		wcscpy(path + length, L"\\");

	free(folder);
	free(relative);

	return path;

error:
	free(path);
	free(folder);
	free(relative);

	return NULL;
}



/* From a path of Windows, with or without a prefix. Returns the length, or -1. */

static ssize_t _wi_windows_string(const wchar_t *path, char *string, size_t size) {
	wchar_t			name[_WI_WINDOWS_NAME_MAX + 1];
	const wchar_t	*end;
	size_t			length = 0;
	int				name_length;

	if(wcsncmp(path, L"\\\\?\\", 4) == 0 || wcsncmp(path, L"\\??\\", 4) == 0)
		path += 4;

	if(path[0] && path[1] == L':') {
		if(size < 4)
			goto too_long;

		string[length++] = '/';
		string[length++] = (char) path[0];
		string[length++] = ':';
		path += 2;
	}
	else if(path[0] == L'\\' || wcsncmp(path, L"UNC\\", 4) == 0 || wcsncmp(path, L"Volume{", 7) == 0) {
		/* on another computer, or a volume without a letter */
		errno = ENOTSUP;

		return -1;
	}

	while(*path) {
		end = path + wcscspn(path, L"\\/");

		if(end - path > _WI_WINDOWS_NAME_MAX)
			goto too_long;

		if(end > path) {
			wmemcpy(name, path, end - path);
			name[end - path] = L'\0';

			if(length + 2 > size)
				goto too_long;

			if(length > 0)
				string[length++] = '/';

			name_length = _wi_windows_decode_name(name, string + length, (int) (size - length));

			if(name_length < 0)
				return _wi_windows_fail(GetLastError() == ERROR_INSUFFICIENT_BUFFER ? ERROR_FILENAME_EXCED_RANGE : ERROR_NO_UNICODE_TRANSLATION);

			length += name_length;
		}

		path = *end ? end + 1 : end;
	}

	if(length >= size)
		goto too_long;

	string[length] = '\0';

	return length;

too_long:
	errno = ENAMETOOLONG;

	return -1;
}



/* From what somebody typed or a program of Windows gave, such as "C:\Folder". Returns NULL if it is on no drive, or depends on
   which one the process is on. */

char * wi_windows_path_from_native(const char *native) {
	wchar_t		*wide, *full = NULL;
	char		*string = NULL;
	DWORD		length;
	size_t		size;
	int			wide_length;

	/* it may already be one of those here */
	if(native[0] == '/' && isalpha((unsigned char) native[1]) && native[2] == ':')
		native++;

	if(native[0] == '/' || (native[0] == '\\' && strncmp(native, "\\\\?\\", 4) != 0) ||
	   (isalpha((unsigned char) native[0]) && native[1] == ':' && native[2] != '/' && native[2] != '\\')) {
		errno = ENOTSUP;

		return NULL;
	}

	wide_length = MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, native, -1, NULL, 0);

	if(wide_length <= 0) {
		errno = EILSEQ;

		return NULL;
	}

	wide = malloc(wide_length * sizeof(wchar_t));

	if(!wide)
		return NULL;

	MultiByteToWideChar(CP_UTF8, 0, native, -1, wide, wide_length);

	/* a name such as DOCUME~1 comes from Windows itself here */
	length = GetLongPathNameW(wide, NULL, 0);

	if(length > 0) {
		full = malloc(length * sizeof(wchar_t));

		if(full && GetLongPathNameW(wide, full, length) == 0) {
			free(full);
			full = NULL;
		}
	}

	size = 3 * wcslen(full ? full : wide) + 8;
	string = malloc(size);

	if(string && _wi_windows_string(full ? full : wide, string, size) < 0) {
		free(string);
		string = NULL;
	}

	/* always the same path for the same drive */
	if(string && string[0] == '/' && isalpha((unsigned char) string[1]) && string[2] == ':')
		string[1] = toupper((unsigned char) string[1]);

	free(full);
	free(wide);

	return string;
}



#pragma mark -

static HANDLE _wi_windows_open_path(const wchar_t *path, DWORD access, DWORD flags) {
	HANDLE		handle;
	int			attempt = 0;

	do {
		handle = CreateFileW(path, access, _WI_WINDOWS_SHARE_ALL, NULL, OPEN_EXISTING, FILE_FLAG_BACKUP_SEMANTICS | flags, NULL);

		if(handle == INVALID_HANDLE_VALUE)
			_wi_windows_check_deletion(0);
	} while(handle == INVALID_HANDLE_VALUE && _wi_windows_is_busy(attempt++));

	return handle;
}



static HANDLE _wi_windows_open_string(const char *string, DWORD access, DWORD flags) {
	HANDLE		handle;
	wchar_t		*path;
	DWORD		windows_error;

	path = _wi_windows_path(string);

	if(!path)
		return INVALID_HANDLE_VALUE;

	handle = _wi_windows_open_path(path, access, flags);
	windows_error = GetLastError();
	free(path);

	if(handle == INVALID_HANDLE_VALUE)
		_wi_windows_fail(windows_error);

	return handle;
}



static int _wi_windows_is_link_tag(DWORD tag) {
	return (tag == IO_REPARSE_TAG_SYMLINK || tag == IO_REPARSE_TAG_MOUNT_POINT);
}



/* Other things than links have such a tag as well, for example files that OneDrive has not loaded yet. */

static int _wi_windows_is_link(HANDLE handle) {
	FILE_ATTRIBUTE_TAG_INFO		info;

	return (GetFileInformationByHandleEx(handle, FileAttributeTagInfo, &info, sizeof(info)) &&
			(info.FileAttributes & FILE_ATTRIBUTE_REPARSE_POINT) && _wi_windows_is_link_tag(info.ReparseTag));
}



static time_t _wi_windows_time(LARGE_INTEGER time) {
	return (time_t) ((time.QuadPart - 116444736000000000LL) / 10000000);
}



static int _wi_windows_stat_handle(HANDLE handle, struct wi_windows_stat *sb) {
	BY_HANDLE_FILE_INFORMATION	info;
	FILE_BASIC_INFO				times;

	memset(sb, 0, sizeof(*sb));

	switch(GetFileType(handle)) {
		case FILE_TYPE_DISK:	break;
		case FILE_TYPE_CHAR:	sb->st_mode = S_IFCHR | 0600; return 0;
		case FILE_TYPE_PIPE:	sb->st_mode = S_IFIFO | 0600; return 0;
		default:				return _wi_windows_fail(ERROR_INVALID_HANDLE);
	}

	if(!GetFileInformationByHandle(handle, &info) || !GetFileInformationByHandleEx(handle, FileBasicInfo, &times, sizeof(times)))
		return _wi_windows_fail(GetLastError());

	if(_wi_windows_is_link(handle))
		sb->st_mode = S_IFLNK | 0777;
	else if(info.dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY)
		sb->st_mode = S_IFDIR | 0755;
	else
		sb->st_mode = S_IFREG | ((info.dwFileAttributes & FILE_ATTRIBUTE_READONLY) ? 0444 : 0644);

	sb->st_dev			= info.dwVolumeSerialNumber;
	sb->st_ino			= ((unsigned long long) info.nFileIndexHigh << 32) | info.nFileIndexLow;
	sb->st_nlink		= info.nNumberOfLinks;
	sb->st_uid			= getuid();
	sb->st_gid			= getgid();
	sb->st_size			= S_ISREG(sb->st_mode) ? ((long long) info.nFileSizeHigh << 32) | info.nFileSizeLow : 0;
	sb->st_blksize		= 4096;
	sb->st_blocks		= (sb->st_size + 511) / 512;
	sb->st_atime		= _wi_windows_time(times.LastAccessTime);
	sb->st_mtime		= _wi_windows_time(times.LastWriteTime);
	sb->st_mtim.tv_sec	= sb->st_mtime;
	sb->st_mtim.tv_nsec	= (times.LastWriteTime.QuadPart % 10000000) * 100;
	sb->st_ctime		= _wi_windows_time(times.ChangeTime);
	sb->st_birthtime	= _wi_windows_time(times.CreationTime);

	return 0;
}



static int _wi_windows_stat_path(const char *path, struct wi_windows_stat *sb, DWORD flags) {
	HANDLE		handle;
	int			result;

	handle = _wi_windows_open_string(path, FILE_READ_ATTRIBUTES, flags);

	if(handle == INVALID_HANDLE_VALUE)
		return -1;

	result = _wi_windows_stat_handle(handle, sb);

	CloseHandle(handle);

	return result;
}



int wi_windows_stat(const char *path, struct wi_windows_stat *sb) {
	return _wi_windows_stat_path(path, sb, 0);
}



int wi_windows_lstat(const char *path, struct wi_windows_stat *sb) {
	return _wi_windows_stat_path(path, sb, FILE_FLAG_OPEN_REPARSE_POINT);
}



int wi_windows_fstat(int fd, struct wi_windows_stat *sb) {
	return _wi_windows_stat_handle((HANDLE) _get_osfhandle(fd), sb);
}



/* Whether the user could write to a file and replace it, or add something to a folder. The rights to a folder don't tell
   whether the files in it can be replaced, but Windows takes them into account for each file. Everything that exists can be
   read here. */

int wi_windows_access(const char *string, int mode) {
	struct wi_windows_stat	sb;
	HANDLE					handle;

	if(wi_windows_stat(string, &sb) < 0)
		return -1;

	if(!(mode & W_OK))
		return 0;

	handle = _wi_windows_open_string(string, S_ISDIR(sb.st_mode) ? FILE_ADD_FILE | FILE_ADD_SUBDIRECTORY : GENERIC_WRITE | DELETE, 0);

	if(handle == INVALID_HANDLE_VALUE)
		return -1;

	CloseHandle(handle);

	return 0;
}



int wi_windows_is_hidden(const char *string) {
	wchar_t		*path;
	DWORD		attributes;

	path = _wi_windows_path(string);

	if(!path)
		return 0;

	attributes = GetFileAttributesW(path);
	free(path);

	return (attributes != INVALID_FILE_ATTRIBUTES && (attributes & FILE_ATTRIBUTE_HIDDEN));
}



int wi_windows_link(const char *string, const char *newstring) {
	wchar_t				*path, *newpath;
	BOOL				result = 0;
	DWORD				windows_error = ERROR_NOT_ENOUGH_MEMORY;

	path = _wi_windows_path(string);

	if(!path)
		return -1;

	newpath = _wi_windows_path(newstring);

	if(newpath) {
		result = CreateHardLinkW(newpath, path, NULL);
		windows_error = GetLastError();
	}

	free(path);

	if(!newpath)
		return -1;

	free(newpath);

	return result ? 0 : _wi_windows_fail(windows_error);
}



int wi_windows_statvfs(const char *string, struct statvfs *sb) {
	ULARGE_INTEGER		available, total, unused;
	wchar_t				*path, *name;
	BOOL				result;
	DWORD				windows_error;

	path = _wi_windows_path(string);

	if(!path)
		return -1;

	result = GetDiskFreeSpaceExW(path, &available, &total, &unused);
	windows_error = GetLastError();

	/* it only takes folders */
	if(!result && windows_error == ERROR_DIRECTORY && (name = wcsrchr(path, L'\\'))) {
		name[1] = 0;
		result = GetDiskFreeSpaceExW(path, &available, &total, &unused);
		windows_error = GetLastError();
	}

	free(path);

	if(!result)
		return _wi_windows_fail(windows_error);

	memset(sb, 0, sizeof(*sb));

	sb->f_bsize		= 4096;
	sb->f_frsize	= 4096;
	sb->f_blocks	= total.QuadPart / 4096;
	sb->f_bfree		= unused.QuadPart / 4096;
	sb->f_bavail	= available.QuadPart / 4096;
	sb->f_namemax	= _WI_WINDOWS_NAME_MAX;

	return 0;
}



/* Some kinds of disks have none. */

static int _wi_windows_has_rights(HANDLE handle) {
	DWORD		flags;

	return !GetVolumeInformationByHandleW(handle, NULL, 0, NULL, NULL, &flags, NULL, 0) || (flags & FILE_PERSISTENT_ACLS);
}



static PSECURITY_DESCRIPTOR _wi_windows_private_descriptor(int is_folder) {
	PSECURITY_DESCRIPTOR		descriptor = NULL;
	union {
		TOKEN_USER				user;
		BYTE					bytes[sizeof(TOKEN_USER) + SECURITY_MAX_SID_SIZE];
	} token_user;
	HANDLE						token;
	wchar_t						acl[512], *user;
	DWORD						length;

	if(!OpenProcessToken(GetCurrentProcess(), TOKEN_QUERY, &token))
		return NULL;

	if(GetTokenInformation(token, TokenUser, &token_user, sizeof(token_user), &length) && ConvertSidToStringSidW(token_user.user.User.Sid, &user)) {
		_snwprintf(acl, sizeof(acl) / sizeof(*acl), is_folder ? _WI_WINDOWS_PRIVATE_FOLDER_ACL : _WI_WINDOWS_PRIVATE_ACL, user);
		LocalFree(user);

		if(!ConvertStringSecurityDescriptorToSecurityDescriptorW(acl, SDDL_REVISION_1, &descriptor, NULL))
			descriptor = NULL;
	}

	CloseHandle(token);

	return descriptor;
}



#pragma mark -

/* Windows has rights for users instead of a mode. What only the owner may read gets such rights, everything else those
   of its folder. A disk that has none is no error. */

/* The handle needs READ_CONTROL and WRITE_DAC. */

static int _wi_windows_set_mode(HANDLE handle, int mode) {
	BY_HANDLE_FILE_INFORMATION	info;
	PSECURITY_DESCRIPTOR		descriptor;
	PACL						acl;
	ACL							empty;
	BOOL						present, defaulted;
	DWORD						windows_error;

	if((mode & 077) == 0) {
		descriptor = _wi_windows_private_descriptor(GetFileInformationByHandle(handle, &info) && (info.dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY));

		if(descriptor && GetSecurityDescriptorDacl(descriptor, &present, &acl, &defaulted))
			windows_error = SetSecurityInfo(handle, SE_FILE_OBJECT, DACL_SECURITY_INFORMATION | PROTECTED_DACL_SECURITY_INFORMATION, NULL, NULL, acl, NULL);
		else
			windows_error = GetLastError();

		LocalFree(descriptor);
	} else {
		InitializeAcl(&empty, sizeof(empty), ACL_REVISION);
		windows_error = SetSecurityInfo(handle, SE_FILE_OBJECT, DACL_SECURITY_INFORMATION | UNPROTECTED_DACL_SECURITY_INFORMATION, NULL, NULL, &empty, NULL);
	}

	return (windows_error == ERROR_SUCCESS) ? 0 : _wi_windows_fail(windows_error);
}



/* Something that is not a link, but whose contents another part of the system has to bring, such as a file in the cloud. It
   can only be read if it is opened as usual, and a link may have taken its place meanwhile. */

static int _wi_windows_reopen(const char *string, int flags, const BY_HANDLE_FILE_INFORMATION *known) {
	BY_HANDLE_FILE_INFORMATION	info;
	HANDLE						handle;
	int							fd;

	fd = wi_windows_open(string, flags & ~(O_NOFOLLOW | O_CREAT | O_EXCL | O_TRUNC));

	if(fd < 0)
		return -1;

	handle = (HANDLE) _get_osfhandle(fd);

	if(!GetFileInformationByHandle(handle, &info) || info.dwVolumeSerialNumber != known->dwVolumeSerialNumber ||
	   info.nFileIndexHigh != known->nFileIndexHigh || info.nFileIndexLow != known->nFileIndexLow) {
		_close(fd);
		errno = ELOOP;

		return -1;
	}

	if((flags & O_TRUNC) && !SetEndOfFile(handle)) {
		_wi_windows_fail(GetLastError());
		_close(fd);

		return -1;
	}

	return fd;
}



int wi_windows_open(const char *string, int flags, ...) {
	SECURITY_ATTRIBUTES		security = { .nLength = sizeof(security) };
	BY_HANDLE_FILE_INFORMATION	info;
	HANDLE					handle;
	wchar_t					*path;
	va_list					ap;
	DWORD					access, disposition, windows_error, attributes;
	int						fd, is_link, mode = 0, attempt = 0;

	if(flags & O_CREAT) {
		va_start(ap, flags);
		mode = va_arg(ap, int);
		va_end(ap);
	}

	path = _wi_windows_path(string);

	if(!path)
		return -1;

	switch(flags & (O_RDONLY | O_WRONLY | O_RDWR)) {
		case O_WRONLY:	access = GENERIC_WRITE | FILE_READ_ATTRIBUTES;	break;
		case O_RDWR:	access = GENERIC_READ | GENERIC_WRITE;			break;
		default:		access = GENERIC_READ;							break;
	}

	attributes = FILE_FLAG_BACKUP_SEMANTICS;

	if((flags & (O_CREAT | O_EXCL)) == (O_CREAT | O_EXCL)) {
		disposition = CREATE_NEW;
		/* a link that leads nowhere exists as well */
		attributes |= FILE_FLAG_OPEN_REPARSE_POINT;
	} else {
		disposition = (flags & O_CREAT) ? OPEN_ALWAYS : OPEN_EXISTING;
	}

	if(flags & O_NOFOLLOW)
		attributes |= FILE_FLAG_OPEN_REPARSE_POINT;

	if((flags & O_CREAT) && (mode & 077) == 0) {
		security.lpSecurityDescriptor = _wi_windows_private_descriptor(0);

		if(!security.lpSecurityDescriptor) {
			_wi_windows_fail(GetLastError());
			free(path);

			return -1;
		}
	}

	do {
		handle = CreateFileW(path, access, _WI_WINDOWS_SHARE_ALL, &security, disposition, attributes, NULL);

		if(handle == INVALID_HANDLE_VALUE)
			_wi_windows_check_deletion(flags & O_CREAT);
	} while(handle == INVALID_HANDLE_VALUE && _wi_windows_is_busy(attempt++));

	windows_error = GetLastError();
	LocalFree(security.lpSecurityDescriptor);

	if(handle == INVALID_HANDLE_VALUE) {
		attributes = GetFileAttributesW(path);
		free(path);

		if(windows_error == ERROR_ACCESS_DENIED && (flags & (O_WRONLY | O_RDWR)) &&
		   attributes != INVALID_FILE_ATTRIBUTES && (attributes & FILE_ATTRIBUTE_DIRECTORY)) {
			errno = EISDIR;

			return -1;
		}

		return _wi_windows_fail(windows_error);
	}

	free(path);

	if((flags & O_NOFOLLOW) && GetFileInformationByHandle(handle, &info) && (info.dwFileAttributes & FILE_ATTRIBUTE_REPARSE_POINT)) {
		is_link = _wi_windows_is_link(handle);
		CloseHandle(handle);

		if(!is_link)
			return _wi_windows_reopen(string, flags, &info);

		errno = ELOOP;

		return -1;
	}

	if((flags & (O_WRONLY | O_RDWR | O_DIRECTORY)) && GetFileInformationByHandle(handle, &info) &&
	   !(info.dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY) == !!(flags & O_DIRECTORY)) {
		CloseHandle(handle);
		errno = (flags & O_DIRECTORY) ? ENOTDIR : EISDIR;

		return -1;
	}

	if((flags & O_TRUNC) && !SetEndOfFile(handle)) {
		_wi_windows_fail(GetLastError());
		CloseHandle(handle);

		return -1;
	}

	fd = _open_osfhandle((intptr_t) handle, (flags & (O_RDONLY | O_APPEND)) | O_BINARY | O_NOINHERIT);

	if(fd < 0)
		CloseHandle(handle);

	return fd;
}



/* Takes the place of CreateFileW() in other libraries, so that nobody else can read what they create. A file that is already
   there keeps its rights. */

HANDLE WINAPI wi_windows_create_private_file(LPCWSTR path, DWORD access, DWORD sharing, LPSECURITY_ATTRIBUTES attributes, DWORD disposition, DWORD flags, HANDLE template) {
	SECURITY_ATTRIBUTES		security = { .nLength = sizeof(security) };
	HANDLE					handle;
	DWORD					windows_error;

	if(disposition == OPEN_EXISTING || disposition == TRUNCATE_EXISTING)
		return CreateFileW(path, access, sharing, attributes, disposition, flags, template);

	security.bInheritHandle			= (attributes && attributes->bInheritHandle);
	security.lpSecurityDescriptor	= _wi_windows_private_descriptor(0);

	if(!security.lpSecurityDescriptor)
		return INVALID_HANDLE_VALUE;

	handle			= CreateFileW(path, access, sharing, &security, disposition, flags, template);
	windows_error	= GetLastError();
	LocalFree(security.lpSecurityDescriptor);
	SetLastError(windows_error);

	return handle;
}



/* Leaves the position of the file as it is, but another thread must not read or write at the same time. */

ssize_t wi_windows_pread(int fd, void *buffer, size_t length, long long offset) {
	LARGE_INTEGER	zero = { .QuadPart = 0 }, position;
	OVERLAPPED		overlapped = { .Offset = (DWORD) offset, .OffsetHigh = (DWORD) (offset >> 32) };
	HANDLE			handle = (HANDLE) _get_osfhandle(fd);
	DWORD			count = 0, windows_error = ERROR_SUCCESS;

	if(!SetFilePointerEx(handle, zero, &position, FILE_CURRENT))
		return _wi_windows_fail(GetLastError());

	if(!ReadFile(handle, buffer, (length > INT_MAX) ? INT_MAX : (DWORD) length, &count, &overlapped))
		windows_error = GetLastError();

	if(!SetFilePointerEx(handle, position, NULL, FILE_BEGIN))
		return _wi_windows_fail(GetLastError());

	return (windows_error == ERROR_SUCCESS || windows_error == ERROR_HANDLE_EOF) ? (ssize_t) count : _wi_windows_fail(windows_error);
}



/* Always without a conversion of line breaks. */

FILE * wi_windows_fdopen(int fd, const char *mode) {
	char		binary[8];

	snprintf(binary, sizeof(binary), "%.5sb", mode);

	return _fdopen(fd, binary);
}



FILE * wi_windows_fopen(const char *path, const char *mode) {
	FILE		*fp;
	int			fd, flags, update;

	update = (strchr(mode, '+') != NULL);

	switch(*mode) {
		case 'r':	flags = update ? O_RDWR : O_RDONLY;										break;
		case 'w':	flags = (update ? O_RDWR : O_WRONLY) | O_CREAT | O_TRUNC;				break;
		case 'a':	flags = (update ? O_RDWR : O_WRONLY) | O_CREAT | O_APPEND;				break;
		default:	errno = EINVAL;															return NULL;
	}

	fd = wi_windows_open(path, flags, 0666);

	if(fd < 0)
		return NULL;

	fp = wi_windows_fdopen(fd, mode);

	if(!fp)
		close(fd);

	return fp;
}



FILE * wi_windows_freopen(const char *path, const char *mode, FILE *fp) {
	fclose(fp);

	return wi_windows_fopen(path, mode);
}



int wi_windows_mkstemp(char *template) {
	static const char	characters[] = "abcdefghijklmnopqrstuvwxyz0123456789";
	unsigned char		byte;
	size_t				length, i;
	int					fd, attempt;

	length = strlen(template);

	for(attempt = 0; attempt < 100; attempt++) {
		for(i = length; i > 0 && (attempt > 0 ? i > length - 6 : template[i - 1] == 'X'); i--) {
			arc4random_buf(&byte, sizeof(byte));
			template[i - 1] = characters[byte % (sizeof(characters) - 1)];
		}

		fd = wi_windows_open(template, O_RDWR | O_CREAT | O_EXCL, 0600);

		if(fd >= 0 || errno != EEXIST)
			return fd;
	}

	return -1;
}



/* Deletes itself when it is closed. */

FILE * wi_windows_tmpfile(void) {
	wchar_t		folder[MAX_PATH + 1], path[MAX_PATH + 48];
	HANDLE		handle;
	DWORD		length;
	uint64_t	number;
	FILE		*fp;
	int			fd;

	length = GetTempPathW(MAX_PATH + 1, folder);

	if(length == 0 || length > MAX_PATH) {
		errno = ENOENT;

		return NULL;
	}

	arc4random_buf(&number, sizeof(number));
	swprintf(path, sizeof(path) / sizeof(*path), L"%lswired-%016llx.tmp", folder, (unsigned long long) number);

	handle = CreateFileW(path, GENERIC_READ | GENERIC_WRITE | DELETE, _WI_WINDOWS_SHARE_ALL, NULL, CREATE_NEW,
						 FILE_ATTRIBUTE_TEMPORARY | FILE_FLAG_DELETE_ON_CLOSE, NULL);

	if(handle == INVALID_HANDLE_VALUE) {
		_wi_windows_fail(GetLastError());

		return NULL;
	}

	fd = _open_osfhandle((intptr_t) handle, O_BINARY | O_NOINHERIT);

	if(fd < 0) {
		CloseHandle(handle);

		return NULL;
	}

	fp = wi_windows_fdopen(fd, "w+");

	if(!fp)
		close(fd);

	return fp;
}



int wi_windows_ftruncate(int fd, long long length) {
	FILE_END_OF_FILE_INFO		info = { .EndOfFile.QuadPart = length };

	if(!SetFileInformationByHandle((HANDLE) _get_osfhandle(fd), FileEndOfFileInfo, &info, sizeof(info)))
		return _wi_windows_fail(GetLastError());

	return 0;
}



int wi_windows_truncate(const char *path, long long length) {
	int		fd, result;

	fd = wi_windows_open(path, O_WRONLY);

	if(fd < 0)
		return -1;

	result = wi_windows_ftruncate(fd, length);
	close(fd);

	return result;
}



int wi_windows_chmod(const char *path, int mode) {
	HANDLE		handle;
	int			result;

	handle = _wi_windows_open_string(path, FILE_READ_ATTRIBUTES | READ_CONTROL | WRITE_DAC, 0);

	if(handle == INVALID_HANDLE_VALUE)
		return -1;

	result = _wi_windows_has_rights(handle) ? _wi_windows_set_mode(handle, mode) : 0;
	CloseHandle(handle);

	return result;
}



int wi_windows_fchmod(int fd, int mode) {
	HANDLE		handle = (HANDLE) _get_osfhandle(fd), file;
	int			result;

	if(!_wi_windows_has_rights(handle))
		return 0;

	file = ReOpenFile(handle, READ_CONTROL | WRITE_DAC, _WI_WINDOWS_SHARE_ALL, 0);

	if(file == INVALID_HANDLE_VALUE)
		return _wi_windows_fail(GetLastError());

	result = _wi_windows_set_mode(file, mode);
	CloseHandle(file);

	return result;
}



/* Returns a descriptor for a file that nobody else can open until it is closed, or -1 if somebody has it open. The file can still
   get another name, and another one can take its place. */

int wi_windows_hold(const char *string) {
	HANDLE		handle;
	wchar_t		*path;
	int			fd, attempt = 0;

	path = _wi_windows_path(string);

	if(!path)
		return -1;

	do {
		handle = CreateFileW(path, DELETE | FILE_READ_ATTRIBUTES, FILE_SHARE_DELETE, NULL, OPEN_EXISTING, 0, NULL);
	} while(handle == INVALID_HANDLE_VALUE && _wi_windows_is_busy(attempt++));

	if(handle == INVALID_HANDLE_VALUE)
		_wi_windows_fail(GetLastError());

	free(path);

	if(handle == INVALID_HANDLE_VALUE)
		return -1;

	fd = _open_osfhandle((intptr_t) handle, O_RDONLY | O_BINARY | O_NOINHERIT);

	if(fd < 0)
		CloseHandle(handle);

	return fd;
}



/* That of the C library counts all devices, also the one that has nothing to read. */

int wi_windows_isatty(int fd) {
	DWORD		mode;

	return GetConsoleMode((HANDLE) _get_osfhandle(fd), &mode) != 0;
}



/* Only for a file: Windows can't lock folders. */

int wi_windows_flock(int fd, int operation) {
	OVERLAPPED		overlapped = { 0 };
	HANDLE			handle = (HANDLE) _get_osfhandle(fd);

	if(operation & LOCK_UN)
		return UnlockFileEx(handle, 0, MAXDWORD, MAXDWORD, &overlapped) ? 0 : _wi_windows_fail(GetLastError());

	if(LockFileEx(handle, ((operation & LOCK_EX) ? LOCKFILE_EXCLUSIVE_LOCK : 0) | ((operation & LOCK_NB) ? LOCKFILE_FAIL_IMMEDIATELY : 0),
				  0, MAXDWORD, MAXDWORD, &overlapped))
		return 0;

	if(GetLastError() == ERROR_LOCK_VIOLATION || GetLastError() == ERROR_IO_PENDING) {
		errno = EWOULDBLOCK;

		return -1;
	}

	return _wi_windows_fail(GetLastError());
}



#pragma mark -

int wi_windows_mkdir(const char *string, int mode) {
	SECURITY_ATTRIBUTES		security = { .nLength = sizeof(security) };
	wchar_t					*path;
	BOOL					result;
	DWORD					windows_error;
	int						attempt = 0;

	path = _wi_windows_path(string);

	if(!path)
		return -1;

	if((mode & 077) == 0) {
		security.lpSecurityDescriptor = _wi_windows_private_descriptor(1);

		if(!security.lpSecurityDescriptor) {
			_wi_windows_fail(GetLastError());
			free(path);

			return -1;
		}
	}

	do {
		result = CreateDirectoryW(path, &security);

		if(!result)
			_wi_windows_check_deletion(1);
	} while(!result && _wi_windows_is_busy(attempt++));

	windows_error = GetLastError();
	LocalFree(security.lpSecurityDescriptor);
	free(path);

	return result ? 0 : _wi_windows_fail(windows_error);
}



int wi_windows_chdir(const char *string) {
	struct wi_windows_stat	sb;
	wchar_t					*path, *old_path;

	if(wi_windows_stat(string, &sb) < 0)
		return -1;

	if(!S_ISDIR(sb.st_mode)) {
		errno = ENOTDIR;

		return -1;
	}

	path = _wi_windows_path(string);

	if(!path)
		return -1;

	/* for other libraries; what is here does not depend on it */
	SetCurrentDirectoryW(path + _WI_WINDOWS_PREFIX_LENGTH);

	AcquireSRWLockExclusive(&_wi_windows_folder_lock);
	old_path = _wi_windows_folder;
	_wi_windows_folder = path;
	ReleaseSRWLockExclusive(&_wi_windows_folder_lock);

	free(old_path);

	return 0;
}



/* The name is free at once, even if another program still has the file open. */

static int _wi_windows_delete(const char *string, int is_folder) {
	FILE_DISPOSITION_INFO		old_info = { .DeleteFile = TRUE };
	BY_HANDLE_FILE_INFORMATION	info;
	HANDLE						handle;
	DWORD						flags = _WI_WINDOWS_DISPOSITION_FLAGS;
	int							found_folder, attempt = 0, result = 0;
	BOOL						deleted;

	handle = _wi_windows_open_string(string, DELETE | FILE_READ_ATTRIBUTES, FILE_FLAG_OPEN_REPARSE_POINT);

	if(handle == INVALID_HANDLE_VALUE)
		return -1;

	if(!GetFileInformationByHandle(handle, &info)) {
		_wi_windows_fail(GetLastError());
		CloseHandle(handle);

		return -1;
	}

	found_folder = ((info.dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY) && !_wi_windows_is_link(handle));

	if(found_folder != is_folder) {
		CloseHandle(handle);
		errno = is_folder ? ENOTDIR : EPERM;

		return -1;
	}

	do {
		deleted = SetFileInformationByHandle(handle, _WI_WINDOWS_DISPOSITION_EX, &flags, sizeof(flags));

		/* not on every kind of disk */
		if(!deleted && (GetLastError() == ERROR_INVALID_PARAMETER || GetLastError() == ERROR_INVALID_FUNCTION || GetLastError() == ERROR_NOT_SUPPORTED))
			deleted = SetFileInformationByHandle(handle, FileDispositionInfo, &old_info, sizeof(old_info));
	} while(!deleted && _wi_windows_is_busy(attempt++));

	if(!deleted)
		result = _wi_windows_fail(GetLastError());

	CloseHandle(handle);

	return result;
}



int wi_windows_unlink(const char *path) {
	return _wi_windows_delete(path, 0);
}



int wi_windows_rmdir(const char *path) {
	return _wi_windows_delete(path, 1);
}



static int _wi_windows_rename(const char *from_string, const char *to_string, int replaces) {
	_wi_windows_rename_info_t	*info;
	HANDLE						handle;
	wchar_t						*path;
	size_t						length, size;
	int							attempt = 0, result = 0;
	BOOL						renamed;

	path = _wi_windows_path(to_string);

	if(!path)
		return -1;

	handle = _wi_windows_open_string(from_string, DELETE | SYNCHRONIZE | FILE_READ_ATTRIBUTES, FILE_FLAG_OPEN_REPARSE_POINT);

	if(handle == INVALID_HANDLE_VALUE) {
		free(path);

		return -1;
	}

	length	= wcslen(path) * sizeof(wchar_t);
	size	= sizeof(*info) + length;
	info	= calloc(1, size);

	if(!info) {
		CloseHandle(handle);
		free(path);

		return -1;
	}

	info->length = (DWORD) length;
	memcpy(info->name, path, length);

	do {
		info->flags = _WI_WINDOWS_RENAME_FLAGS | (replaces ? _WI_WINDOWS_RENAME_REPLACE : 0);
		renamed = SetFileInformationByHandle(handle, _WI_WINDOWS_RENAME_EX, info, (DWORD) size);

		/* not on every kind of disk */
		if(!renamed && (GetLastError() == ERROR_INVALID_PARAMETER || GetLastError() == ERROR_INVALID_FUNCTION || GetLastError() == ERROR_NOT_SUPPORTED)) {
			info->flags = replaces;
			renamed = SetFileInformationByHandle(handle, FileRenameInfo, info, (DWORD) size);

			/* there, a file that somebody has open can't be replaced */
			if(!renamed && GetLastError() == ERROR_ACCESS_DENIED)
				SetLastError(ERROR_SHARING_VIOLATION);
		}
	} while(!renamed && _wi_windows_is_busy(attempt++));

	if(!renamed)
		result = _wi_windows_fail(GetLastError());

	free(info);
	CloseHandle(handle);
	free(path);

	return result;
}



int wi_windows_rename(const char *from_path, const char *to_path) {
	return _wi_windows_rename(from_path, to_path, 1);
}



/* Fails with EEXIST if there is something with that name. */

int wi_windows_rename_exclusive(const char *from_path, const char *to_path) {
	return _wi_windows_rename(from_path, to_path, 0);
}



#pragma mark -

ssize_t wi_windows_readlink(const char *path, char *buffer, size_t size) {
	union {
		_wi_windows_reparse_data_t	data;
		char						bytes[MAXIMUM_REPARSE_DATA_BUFFER_SIZE];
	}							*reparse;
	HANDLE						handle;
	wchar_t						*target;
	char						*string;
	const char					*names;
	DWORD						length, windows_error;
	BOOL						success;
	ssize_t						result = -1;

	handle = _wi_windows_open_string(path, FILE_READ_ATTRIBUTES, FILE_FLAG_OPEN_REPARSE_POINT);

	if(handle == INVALID_HANDLE_VALUE)
		return -1;

	if(!_wi_windows_is_link(handle)) {
		CloseHandle(handle);
		errno = EINVAL;

		return -1;
	}

	reparse	= calloc(1, sizeof(*reparse) + sizeof(wchar_t));
	string	= malloc(size + 1);

	if(!reparse || !string) {
		CloseHandle(handle);
		goto end;
	}

	success = DeviceIoControl(handle, FSCTL_GET_REPARSE_POINT, NULL, 0, reparse, sizeof(*reparse), &length, NULL);
	windows_error = GetLastError();
	CloseHandle(handle);

	if(!success) {
		_wi_windows_fail(windows_error);
		goto end;
	}

	names = (const char *) reparse->data.names;

	if(reparse->data.tag == IO_REPARSE_TAG_SYMLINK)
		names += sizeof(ULONG);

	if(names + reparse->data.substitute_offset + reparse->data.substitute_length > reparse->bytes + sizeof(*reparse)) {
		errno = EIO;
		goto end;
	}

	target = (wchar_t *) (names + reparse->data.substitute_offset);
	target[reparse->data.substitute_length / sizeof(wchar_t)] = L'\0';

	result = _wi_windows_string(target, string, size + 1);

	/* a volume that is mounted in a folder is no link to another path */
	if(result < 0 && errno == ENOTSUP)
		errno = EINVAL;

	if(result > 0)
		memcpy(buffer, string, result);

end:
	free(string);
	free(reparse);

	return result;
}



/* Links between folders of this computer. Unlike symbolic links, everybody may create them. */

static int _wi_windows_create_junction(const wchar_t *target, const wchar_t *path) {
	_wi_windows_reparse_data_t	*data;
	HANDLE						handle;
	const wchar_t				*name = target + _WI_WINDOWS_PREFIX_LENGTH;
	size_t						length, size;
	DWORD						unused, windows_error;
	BOOL						success;

	length	= wcslen(name) * sizeof(wchar_t);
	size	= sizeof(*data) + 2 * length + 6 * sizeof(wchar_t);

	if(size > MAXIMUM_REPARSE_DATA_BUFFER_SIZE)
		return _wi_windows_fail(ERROR_FILENAME_EXCED_RANGE);

	data = calloc(1, size);

	if(!data)
		return -1;

	data->tag				= IO_REPARSE_TAG_MOUNT_POINT;
	data->substitute_length	= (WORD) (4 * sizeof(wchar_t) + length);
	data->print_offset		= data->substitute_length + sizeof(wchar_t);
	data->print_length		= (WORD) length;
	data->length			= data->print_offset + data->print_length + sizeof(wchar_t) + 4 * sizeof(WORD);

	memcpy(data->names, L"\\??\\", 4 * sizeof(wchar_t));
	memcpy(data->names + 4, name, length);
	memcpy((char *) data->names + data->print_offset, name, length);

	if(!CreateDirectoryW(path, NULL)) {
		windows_error = GetLastError();
		free(data);

		return _wi_windows_fail(windows_error);
	}

	handle			= _wi_windows_open_path(path, GENERIC_WRITE, FILE_FLAG_OPEN_REPARSE_POINT);
	success			= (handle != INVALID_HANDLE_VALUE &&
					   DeviceIoControl(handle, FSCTL_SET_REPARSE_POINT, data, data->length + 8, NULL, 0, &unused, NULL));
	windows_error	= GetLastError();

	if(handle != INVALID_HANDLE_VALUE)
		CloseHandle(handle);

	free(data);

	if(!success) {
		RemoveDirectoryW(path);

		return _wi_windows_fail(windows_error);
	}

	return 0;
}



/* Needs a privilege or the developer mode, except for folders with an absolute path. */

int wi_windows_symlink(const char *target, const char *string) {
	struct wi_windows_stat	sb;
	wchar_t					*path = NULL, *target_path = NULL;
	char					*full_target;
	const char				*slash;
	size_t					length;
	DWORD					flags, windows_error;
	int						is_folder, result = -1;
	wchar_t					*p, *name;

	/* a relative one starts at the folder of the link */
	slash	= (*target == '/') ? NULL : strrchr(string, '/');
	length	= slash ? (size_t) (slash - string) + 1 : 0;

	full_target = malloc(length + strlen(target) + 1);

	if(!full_target)
		return -1;

	memcpy(full_target, string, length);
	strcpy(full_target + length, target);

	is_folder	= (wi_windows_stat(full_target, &sb) == 0 && S_ISDIR(sb.st_mode));
	path		= _wi_windows_path(string);

	if(!path)
		goto end;

	if(*target == '/') {
		if(is_folder) {
			target_path = _wi_windows_path(target);

			if(target_path)
				result = _wi_windows_create_junction(target_path, path);

			goto end;
		}

		target_path = _wi_windows_path(target);

		if(!target_path)
			goto end;
	} else {
		length = MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, target, -1, NULL, 0);
		target_path = length ? malloc(length * sizeof(wchar_t)) : NULL;

		if(!target_path) {
			errno = length ? ENOMEM : EILSEQ;
			goto end;
		}

		MultiByteToWideChar(CP_UTF8, 0, target, -1, target_path, (int) length);

		for(name = p = target_path; ; p++) {
			if(*p && *p != L'/')
				continue;

			if(!(name + 1 == p && name[0] == L'.') && !(name + 2 == p && name[0] == L'.' && name[1] == L'.'))
				_wi_windows_encode_name(name, (int) (p - name));

			if(!*p)
				break;

			*p = L'\\';
			name = p + 1;
		}
	}

	flags = SYMBOLIC_LINK_FLAG_ALLOW_UNPRIVILEGED_CREATE | (is_folder ? SYMBOLIC_LINK_FLAG_DIRECTORY : 0);

	if(CreateSymbolicLinkW(path, (*target == '/') ? target_path + _WI_WINDOWS_PREFIX_LENGTH : target_path, flags)) {
		result = 0;
	} else {
		windows_error = GetLastError();
		_wi_windows_fail(windows_error);
	}

end:
	free(target_path);
	free(path);
	free(full_target);

	return result;
}



char * wi_windows_realpath(const char *string, char *resolved_path) {
	HANDLE		handle;
	wchar_t		*path;
	DWORD		length;
	ssize_t		result = -1;

	handle = _wi_windows_open_string(string, FILE_READ_ATTRIBUTES, 0);

	if(handle == INVALID_HANDLE_VALUE)
		return NULL;

	length	= GetFinalPathNameByHandleW(handle, NULL, 0, FILE_NAME_NORMALIZED | VOLUME_NAME_DOS);
	path	= length ? malloc((length + 1) * sizeof(wchar_t)) : NULL;

	if(path && GetFinalPathNameByHandleW(handle, path, length + 1, FILE_NAME_NORMALIZED | VOLUME_NAME_DOS) > 0)
		result = _wi_windows_string(path, resolved_path, MAXPATHLEN);
	else
		_wi_windows_fail(length ? ERROR_NOT_ENOUGH_MEMORY : GetLastError());

	CloseHandle(handle);
	free(path);

	return (result < 0) ? NULL : resolved_path;
}



#pragma mark -

struct wi_windows_dir * wi_windows_opendir(const char *string) {
	struct wi_windows_dir	*dir;
	struct wi_windows_stat	sb;
	wchar_t					*path, *pattern;
	DWORD					windows_error;

	/* the search below would find nothing in a file, or say that the path is wrong */
	if(wi_windows_stat(string, &sb) < 0)
		return NULL;

	if(!S_ISDIR(sb.st_mode)) {
		errno = ENOTDIR;

		return NULL;
	}

	path = _wi_windows_path(string);

	if(!path)
		return NULL;

	pattern	= malloc((wcslen(path) + 3) * sizeof(wchar_t));
	dir		= calloc(1, sizeof(*dir));

	if(!pattern || !dir) {
		free(pattern);
		free(path);
		free(dir);

		return NULL;
	}

	wcscpy(pattern, path);
	wcscat(pattern, (path[wcslen(path) - 1] == L'\\') ? L"*" : L"\\*");

	dir->handle = FindFirstFileExW(pattern, FindExInfoBasic, &dir->data, FindExSearchNameMatch, NULL, FIND_FIRST_EX_LARGE_FETCH);

	if(dir->handle == INVALID_HANDLE_VALUE)
		_wi_windows_check_deletion(0);

	windows_error = GetLastError();
	free(pattern);
	free(path);

	dir->has_data = (dir->handle != INVALID_HANDLE_VALUE);

	/* the folder of a drive has no "." and can be really empty */
	if(!dir->has_data && windows_error != ERROR_FILE_NOT_FOUND) {
		free(dir);
		_wi_windows_fail(windows_error);

		return NULL;
	}

	return dir;
}



struct wi_windows_dirent * wi_windows_readdir(struct wi_windows_dir *dir) {
	int		found = 0;

	if(dir->handle == INVALID_HANDLE_VALUE)
		return NULL;

	while(!found) {
		if(!dir->has_data && !FindNextFileW(dir->handle, &dir->data)) {
			if(GetLastError() != ERROR_NO_MORE_FILES)
				_wi_windows_fail(GetLastError());

			return NULL;
		}

		dir->has_data = 0;

		/* not a name that could be told to anybody if it is no valid Unicode or has control characters */
		found = (_wi_windows_decode_name(dir->data.cFileName, dir->entry.d_name, sizeof(dir->entry.d_name)) >= 0);
	}

	if((dir->data.dwFileAttributes & FILE_ATTRIBUTE_REPARSE_POINT) && _wi_windows_is_link_tag(dir->data.dwReserved0))
		dir->entry.d_type = DT_LNK;
	else if(dir->data.dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY)
		dir->entry.d_type = DT_DIR;
	else
		dir->entry.d_type = DT_REG;

	return &dir->entry;
}



int wi_windows_closedir(struct wi_windows_dir *dir) {
	if(dir->handle != INVALID_HANDLE_VALUE)
		FindClose(dir->handle);

	free(dir);

	return 0;
}
