/* What only Windows needs, see windows/wi-windows-files.c. */

#include "config.h"

#include <signal.h>
#include <string.h>

#include <wired/wired.h>

#include <windows.h>
#include <aclapi.h>
#include <sddl.h>

#include "test.h"

WI_TEST_EXPORT void						wi_test_windows_names(void);
WI_TEST_EXPORT void						wi_test_windows_stand_ins(void);
WI_TEST_EXPORT void						wi_test_windows_control_characters(void);
WI_TEST_EXPORT void						wi_test_windows_real_names(void);
WI_TEST_EXPORT void						wi_test_windows_other_drives(void);
WI_TEST_EXPORT void						wi_test_windows_native_paths(void);
WI_TEST_EXPORT void						wi_test_windows_short_names(void);
WI_TEST_EXPORT void						wi_test_windows_long_paths(void);
WI_TEST_EXPORT void						wi_test_windows_open_files(void);
WI_TEST_EXPORT void						wi_test_windows_links(void);
WI_TEST_EXPORT void						wi_test_windows_private_files(void);
WI_TEST_EXPORT void						wi_test_windows_replaceable_files(void);
WI_TEST_EXPORT void						wi_test_windows_files_of_other_libraries(void);
WI_TEST_EXPORT void						wi_test_windows_without_administrator(void);
WI_TEST_EXPORT void						wi_test_windows_free_space(void);
WI_TEST_EXPORT void						wi_test_windows_signals(void);
WI_TEST_EXPORT void						wi_test_windows_shut_sockets(void);

static wi_string_t *					_wi_test_windows_folder(void);
static void								_wi_test_windows_wide_path(wi_string_t *, const wchar_t *, wchar_t *);
static wi_string_t *					_wi_test_windows_contents(wi_string_t *);
static wi_boolean_t						_wi_test_windows_exists(wi_string_t *);


static wi_string_t * _wi_test_windows_folder(void) {
	wi_string_t		*path;

	path = wi_fs_temporary_path_with_template(WI_STR(WI_TEST_FOLDER "/libwired-tests.XXXXXXXX"));

	WI_TEST_ASSERT_TRUE(wi_fs_create_directory(path, 0700), "%m");

	return path;
}



/* as Windows itself has it, without libwired */

static void _wi_test_windows_wide_path(wi_string_t *path, const wchar_t *name, wchar_t *wide) {
	WI_TEST_ASSERT_TRUE(MultiByteToWideChar(CP_UTF8, 0, wi_string_cstring(path) + 1, -1, wide, MAX_PATH) > 0, "");

	for(wchar_t *p = wide; *p; p++) {
		if(*p == L'/')
			*p = L'\\';
	}

	wcscat(wide, L"\\");
	wcscat(wide, name);
}



static wi_string_t * _wi_test_windows_contents(wi_string_t *path) {
	return wi_autorelease(wi_string_init_with_contents_of_file(wi_string_alloc(), path));
}



static wi_boolean_t _wi_test_windows_exists(wi_string_t *path) {
	wi_fs_stat_t	sb;

	return wi_fs_lstat_path(path, &sb);
}



void wi_test_windows_names(void) {
	static const char	*names[] = {
		"a:b", "C:", "a:stream:$DATA", "what?", "<\"|*>", "back\\slash", "..\\up", "end.", "end..", "end ", "...", " ",
		"CON", "con.txt", "Aux", "NUL", "nul.tar.gz", "COM1", "lpt9.x", "CONIN$", "Gr\303\266\303\237e", "\360\237\230\200", "Icon\r"
	};
	wi_string_t			*path, *name, *file;
	wi_array_t			*contents;
	WIN32_FIND_DATAW	data;
	HANDLE				handle;
	wchar_t				pattern[2 * MAX_PATH];
	size_t				i, count = sizeof(names) / sizeof(names[0]);

	path = _wi_test_windows_folder();

	for(i = 0; i < count; i++) {
		name = wi_string_with_cstring(names[i]);
		file = wi_string_by_appending_path_component(path, name);

		WI_TEST_ASSERT_TRUE(wi_string_write_to_file(name, file), "%@: %m", name);
	}

	contents = wi_fs_directory_contents_at_path(path);

	WI_TEST_ASSERT_EQUALS(wi_array_count(contents), count, "");

	for(i = 0; i < count; i++) {
		name = wi_string_with_cstring(names[i]);
		file = wi_string_by_appending_path_component(path, name);

		WI_TEST_ASSERT_TRUE(wi_array_contains_data(contents, name), "%@", name);
		WI_TEST_ASSERT_EQUAL_INSTANCES(_wi_test_windows_contents(file), name, "");
	}

	_wi_test_windows_wide_path(path, L"*", pattern);
	handle = FindFirstFileW(pattern, &data);

	WI_TEST_ASSERT_TRUE(handle != INVALID_HANDLE_VALUE, "");

	do {
		if(wcscmp(data.cFileName, L".") != 0 && wcscmp(data.cFileName, L"..") != 0) {
			WI_TEST_ASSERT_TRUE(wcspbrk(data.cFileName, L"<>:\"|?*\\") == NULL, "");
			WI_TEST_ASSERT_TRUE(wcschr(L". ", data.cFileName[wcslen(data.cFileName) - 1]) == NULL, "");
		}
	} while(FindNextFileW(handle, &data));

	FindClose(handle);

	WI_TEST_ASSERT_TRUE(wi_fs_delete_path(path), "%m");
}



/* Each file that Windows has must be found under the name it is listed with, whoever created it. */

void wi_test_windows_stand_ins(void) {
	static const wchar_t	*names[] = { L"a\xF03A" L"b", L"\xF041", L"x\xF02E" L"y", L"\xF000", L"z\xF020", L"CO\xF04E", L"\xF02E", L".\xF02E", L"..\xF02E", L"\xD800" };
	wi_string_t				*path, *file;
	wi_array_t				*contents;
	wi_fs_stat_t			sb;
	wchar_t					wide[2 * MAX_PATH];
	HANDLE					handle;
	wi_uinteger_t			i;

	path = _wi_test_windows_folder();

	for(i = 0; i < sizeof(names) / sizeof(names[0]) - 1; i++) {
		_wi_test_windows_wide_path(path, names[i], wide);
		handle = CreateFileW(wide, GENERIC_WRITE, 0, NULL, CREATE_NEW, 0, NULL);

		WI_TEST_ASSERT_TRUE(handle != INVALID_HANDLE_VALUE, "");

		CloseHandle(handle);
	}

	contents = wi_fs_directory_contents_at_path(path);

	WI_TEST_ASSERT_EQUALS(wi_array_count(contents), i, "");
	WI_TEST_ASSERT_TRUE(wi_array_contains_data(contents, WI_STR("a:b")), "");

	for(i = 0; i < wi_array_count(contents); i++) {
		file = wi_string_by_appending_path_component(path, WI_ARRAY(contents, i));

		WI_TEST_ASSERT_TRUE(wi_fs_lstat_path(file, &sb), "%@: %m", file);
		WI_TEST_ASSERT_TRUE(S_ISREG(sb.mode), "%@", file);
	}

	WI_TEST_ASSERT_TRUE(wi_fs_delete_path(path), "%m");
}



/* A client can choose them, and what the server sends must not have control characters because of that. */

void wi_test_windows_control_characters(void) {
	static const char	*names[] = {
		"a\357\200\204b", "\357\200\234", "\357\200\201\357\200\237", "x:\357\200\204", "Icon\r", "an Icon\357\200\215", "Icon\357\200\215\357\200\204",
		"Icon\357\200\215.txt", "\357\200\215", "\357\201\277"
	};
	wi_string_t			*path, *name, *file;
	wi_array_t			*contents;
	const char			*p;
	size_t				i, count = sizeof(names) / sizeof(names[0]);

	path = _wi_test_windows_folder();

	for(i = 0; i < count; i++) {
		name = wi_string_with_cstring(names[i]);

		WI_TEST_ASSERT_TRUE(wi_string_write_to_file(name, wi_string_by_appending_path_component(path, name)), "%@: %m", name);
	}

	contents = wi_fs_directory_contents_at_path(path);

	WI_TEST_ASSERT_EQUALS(wi_array_count(contents), count, "");

	for(i = 0; i < count; i++) {
		name = WI_ARRAY(contents, i);
		file = wi_string_by_appending_path_component(path, name);

		WI_TEST_ASSERT_EQUAL_INSTANCES(_wi_test_windows_contents(file), name, "");
		WI_TEST_ASSERT_EQUAL_INSTANCES(wi_fs_real_path_for_path(file), file, "");

		for(p = wi_string_cstring(name); *p; p++)
			WI_TEST_ASSERT_TRUE((unsigned char) *p >= 32 || wi_is_equal(name, WI_STR("Icon\r")), "%@", name);
	}

	/* a real one can still be used, but not get back out */
	file = wi_string_by_appending_path_component(path, WI_STR("new\004"));

	WI_TEST_ASSERT_TRUE(wi_string_write_to_file(WI_STR("text"), file), "%m");
	WI_TEST_ASSERT_EQUAL_INSTANCES(_wi_test_windows_contents(file), WI_STR("text"), "");
	WI_TEST_ASSERT_FALSE(wi_array_contains_data(wi_fs_directory_contents_at_path(path), WI_STR("new\004")), "");
	WI_TEST_ASSERT_TRUE(wi_array_contains_data(wi_fs_directory_contents_at_path(path), WI_STR("new\357\200\204")), "");
	WI_TEST_ASSERT_TRUE(wi_fs_delete_path(path), "%m");
}



/* Files with names that only some programs can create. What is written with such a name must not become a second file. */

void wi_test_windows_real_names(void) {
	static const wchar_t	*names[] = { L"CON", L"foo.", L"bar ", L"nul.txt" };
	static const char		*strings[] = { "CON", "foo.", "bar ", "nul.txt" };
	wi_string_t				*path, *file;
	wi_array_t				*contents;
	wchar_t					wide[2 * MAX_PATH], full[2 * MAX_PATH];
	HANDLE					handle;
	DWORD					written;
	wi_uinteger_t			i, count = sizeof(names) / sizeof(names[0]);

	path = _wi_test_windows_folder();

	for(i = 0; i < count; i++) {
		_wi_test_windows_wide_path(path, names[i], wide);
		wcscpy(full, L"\\\\?\\");
		wcscat(full, wide);
		handle = CreateFileW(full, GENERIC_WRITE, 0, NULL, CREATE_NEW, 0, NULL);

		WI_TEST_ASSERT_TRUE(handle != INVALID_HANDLE_VALUE, "%s", strings[i]);
		WI_TEST_ASSERT_TRUE(WriteFile(handle, "real", 4, &written, NULL), "");

		CloseHandle(handle);
	}

	/* not the one with a dot */
	WI_TEST_ASSERT_FALSE(_wi_test_windows_exists(wi_string_by_appending_path_component(path, WI_STR("foo"))), "");
	WI_TEST_ASSERT_TRUE(wi_string_write_to_file(WI_STR("text"), wi_string_by_appending_path_component(path, WI_STR("only"))), "%m");
	WI_TEST_ASSERT_FALSE(_wi_test_windows_exists(wi_string_by_appending_path_component(path, WI_STR("only."))), "");

	for(i = 0; i < count; i++) {
		file		= wi_string_by_appending_path_component(path, wi_string_with_cstring(strings[i]));
		contents	= wi_fs_directory_contents_at_path(path);

		WI_TEST_ASSERT_TRUE(wi_array_contains_data(contents, wi_string_with_cstring(strings[i])), "%s", strings[i]);
		WI_TEST_ASSERT_EQUAL_INSTANCES(_wi_test_windows_contents(file), WI_STR("real"), "");
		WI_TEST_ASSERT_TRUE(wi_string_write_to_file(WI_STR("changed"), file), "%m");
		WI_TEST_ASSERT_EQUALS(wi_array_count(wi_fs_directory_contents_at_path(path)), wi_array_count(contents), "");
		WI_TEST_ASSERT_TRUE(wi_fs_delete_path(file), "%m");
		WI_TEST_ASSERT_FALSE(_wi_test_windows_exists(file), "");
		WI_TEST_ASSERT_TRUE(wi_string_write_to_file(WI_STR("new"), file), "%m");
		WI_TEST_ASSERT_EQUAL_INSTANCES(_wi_test_windows_contents(file), WI_STR("new"), "");
		WI_TEST_ASSERT_EQUALS(wi_array_count(wi_fs_directory_contents_at_path(path)), wi_array_count(contents), "");
	}

	WI_TEST_ASSERT_TRUE(wi_fs_delete_path(path), "%m");
}



/* A client can add anything to the path of the shared files, but never leave them. */

void wi_test_windows_other_drives(void) {
	static const char	*paths[] = {
		"C:/Windows", "C:\\Windows", "c:", "\\Windows", "\\\\?\\C:\\Windows", "/Windows", "//?/C:/Windows", "//localhost/c$", "//./C:/Windows",
		"/\\?\\C:\\Windows", "..\\..\\..\\..\\..\\..\\..\\Windows", "/tmp", "/", ""
	};
	wi_string_t			*path;
	size_t				i;

	path = _wi_test_windows_folder();

	WI_TEST_ASSERT_TRUE(wi_fs_change_directory(path), "%m");
	WI_TEST_ASSERT_TRUE(_wi_test_windows_exists(WI_STR("/C:/Windows")), "%m");
	WI_TEST_ASSERT_TRUE(_wi_test_windows_exists(WI_STR("/C:/")), "%m");

	for(i = 0; i < sizeof(paths) / sizeof(paths[0]); i++) {
		WI_TEST_ASSERT_FALSE(_wi_test_windows_exists(wi_string_with_cstring(paths[i])), "%s", paths[i]);
		WI_TEST_ASSERT_FALSE(_wi_test_windows_exists(wi_string_with_format(WI_STR("%@/%s"), path, paths[i])) && paths[i][0] && strcmp(paths[i], "/") != 0,
							 "%s", paths[i]);
	}

	WI_TEST_ASSERT_TRUE(wi_string_write_to_file(WI_STR("text"), WI_STR("C:x")), "%m");
	WI_TEST_ASSERT_EQUAL_INSTANCES(_wi_test_windows_contents(wi_string_by_appending_path_component(path, WI_STR("C:x"))), WI_STR("text"), "");
	WI_TEST_ASSERT_TRUE(wi_fs_change_directory(WI_STR(WI_TEST_FOLDER)), "%m");
	WI_TEST_ASSERT_TRUE(wi_fs_delete_path(path), "%m");
}



void wi_test_windows_native_paths(void) {
	WI_TEST_ASSERT_EQUAL_INSTANCES(wi_fs_path_with_native_path(WI_STR("C:\\a\\b c")), WI_STR("/C:/a/b c"), "");
	WI_TEST_ASSERT_EQUAL_INSTANCES(wi_fs_path_with_native_path(WI_STR("c:/a/b")), WI_STR("/C:/a/b"), "");
	WI_TEST_ASSERT_EQUAL_INSTANCES(wi_fs_path_with_native_path(WI_STR("/C:/a/b")), WI_STR("/C:/a/b"), "");
	WI_TEST_ASSERT_EQUAL_INSTANCES(wi_fs_path_with_native_path(WI_STR("etc/wired.conf")), WI_STR("etc/wired.conf"), "");
	WI_TEST_ASSERT_EQUAL_INSTANCES(wi_fs_path_with_native_path(WI_STR("etc\\wired.conf")), WI_STR("etc/wired.conf"), "");
	WI_TEST_ASSERT_EQUAL_INSTANCES(wi_fs_path_with_native_path(WI_STR("C:\\")), WI_STR("/C:"), "");
	WI_TEST_ASSERT_EQUAL_INSTANCES(wi_fs_path_with_native_path(WI_STR("")), WI_STR(""), "");

	/* on which drive? */
	WI_TEST_ASSERT_NULL(wi_fs_path_with_native_path(WI_STR("/etc/banlist")), "");
	WI_TEST_ASSERT_NULL(wi_fs_path_with_native_path(WI_STR("\\etc\\banlist")), "");
	WI_TEST_ASSERT_NULL(wi_fs_path_with_native_path(WI_STR("C:banlist")), "");
	WI_TEST_ASSERT_NULL(wi_fs_path_with_native_path(WI_STR("//server/share/banlist")), "");
	WI_TEST_ASSERT_NULL(wi_fs_path_with_native_path(WI_STR("\\\\server\\share\\banlist")), "");
}



void wi_test_windows_short_names(void) {
	wi_string_t		*path, *file;
	wchar_t			wide[2 * MAX_PATH], shortened[2 * MAX_PATH];
	char			name[MAX_PATH];

	path = _wi_test_windows_folder();
	file = wi_string_by_appending_path_component(path, WI_STR("a long name of a file.text"));

	WI_TEST_ASSERT_TRUE(wi_string_write_to_file(WI_STR("text"), file), "%m");

	_wi_test_windows_wide_path(path, L"a long name of a file.text", wide);

	/* not every volume has them */
	if(GetShortPathNameW(wide, shortened, 2 * MAX_PATH) > 0 && wcschr(wcsrchr(shortened, L'\\'), L'~')) {
		WideCharToMultiByte(CP_UTF8, 0, wcsrchr(shortened, L'\\') + 1, -1, name, sizeof(name), NULL, NULL);

		WI_TEST_ASSERT_FALSE(_wi_test_windows_exists(wi_string_by_appending_path_component(path, wi_string_with_cstring(name))), "%s", name);
		WI_TEST_ASSERT_EQUALS(wi_error_code(), ENOENT, "");
	}

	/* such a name can also be a real one */
	file = wi_string_by_appending_path_component(path, WI_STR("REAL~1"));

	WI_TEST_ASSERT_TRUE(wi_string_write_to_file(WI_STR("real"), file), "%m");
	WI_TEST_ASSERT_EQUAL_INSTANCES(_wi_test_windows_contents(file), WI_STR("real"), "");
	WI_TEST_ASSERT_TRUE(wi_fs_delete_path(path), "%m");
}



void wi_test_windows_long_paths(void) {
	wi_string_t		*path, *folder, *name, *copy;
	wi_uinteger_t	i;

	path	= _wi_test_windows_folder();
	name	= WI_STR("a folder with a name of fifty characters or about so");
	folder	= wi_string_by_appending_path_component(path, WI_STR("top"));
	copy	= wi_string_by_appending_path_component(path, WI_STR("copy"));

	WI_TEST_ASSERT_TRUE(wi_fs_create_directory(folder, 0755), "%m");

	for(i = 0; i < 12; i++) {
		folder = wi_string_by_appending_path_component(folder, name);

		WI_TEST_ASSERT_TRUE(wi_fs_create_directory(folder, 0755), "%m");
	}

	WI_TEST_ASSERT_TRUE(wi_string_write_to_file(WI_STR("text"), wi_string_by_appending_path_component(folder, WI_STR("file"))), "%m");
	WI_TEST_ASSERT_TRUE(wi_fs_copy_path(wi_string_by_appending_path_component(path, WI_STR("top")), copy), "%m");

	for(i = 0; i < 12; i++)
		copy = wi_string_by_appending_path_component(copy, name);

	WI_TEST_ASSERT_EQUAL_INSTANCES(_wi_test_windows_contents(wi_string_by_appending_path_component(copy, WI_STR("file"))), WI_STR("text"), "");
	WI_TEST_ASSERT_TRUE(wi_fs_delete_path(path), "%m");
	WI_TEST_ASSERT_FALSE(_wi_test_windows_exists(path), "");
}



/* While somebody downloads a file, others can still replace and delete it. */

void wi_test_windows_open_files(void) {
	wi_string_t		*path, *a, *b;
	wi_file_t		*file, *replaced;

	path	= _wi_test_windows_folder();
	a		= wi_string_by_appending_path_component(path, WI_STR("a"));
	b		= wi_string_by_appending_path_component(path, WI_STR("b"));

	WI_TEST_ASSERT_TRUE(wi_string_write_to_file(WI_STR("first\n"), a), "%m");
	WI_TEST_ASSERT_TRUE(wi_string_write_to_file(WI_STR("second\n"), b), "%m");

	replaced	= wi_file_for_reading(b);
	file		= wi_file_for_reading(a);

	WI_TEST_ASSERT_TRUE(wi_fs_rename_path(a, b), "%m");
	WI_TEST_ASSERT_FALSE(_wi_test_windows_exists(a), "");
	WI_TEST_ASSERT_EQUAL_INSTANCES(_wi_test_windows_contents(b), WI_STR("first\n"), "");
	WI_TEST_ASSERT_TRUE(wi_fs_delete_path(b), "%m");
	WI_TEST_ASSERT_FALSE(_wi_test_windows_exists(b), "");
	WI_TEST_ASSERT_TRUE(wi_string_write_to_file(WI_STR("third\n"), b), "%m");
	WI_TEST_ASSERT_TRUE(wi_fs_delete_path(path), "%m");
	WI_TEST_ASSERT_FALSE(_wi_test_windows_exists(path), "");
	WI_TEST_ASSERT_EQUAL_INSTANCES(wi_file_read_line(file), WI_STR("first"), "");
	WI_TEST_ASSERT_EQUAL_INSTANCES(wi_file_read_line(replaced), WI_STR("second"), "");
}



/* Links to folders are junctions, which need no rights of an administrator. */

void wi_test_windows_links(void) {
	wi_string_t		*path, *folder, *link;
	wi_fs_stat_t	sb;
	wchar_t			wide[2 * MAX_PATH];
	DWORD			attributes;

	path	= _wi_test_windows_folder();
	folder	= wi_string_by_appending_path_component(path, WI_STR("What: a folder?"));
	link	= wi_string_by_appending_path_component(path, WI_STR("link"));

	WI_TEST_ASSERT_TRUE(wi_fs_create_directory(folder, 0755), "%m");
	WI_TEST_ASSERT_TRUE(wi_string_write_to_file(WI_STR("text"), wi_string_by_appending_path_component(folder, WI_STR("file"))), "%m");
	WI_TEST_ASSERT_TRUE(wi_fs_symlink_path(folder, link), "%m");

	_wi_test_windows_wide_path(path, L"link", wide);
	attributes = GetFileAttributesW(wide);

	WI_TEST_ASSERT_TRUE(attributes != INVALID_FILE_ATTRIBUTES && (attributes & FILE_ATTRIBUTE_REPARSE_POINT), "");
	WI_TEST_ASSERT_TRUE(wi_fs_lstat_path(link, &sb), "%m");
	WI_TEST_ASSERT_TRUE(S_ISLNK(sb.mode), "");
	WI_TEST_ASSERT_TRUE(wi_fs_stat_path(link, &sb), "%m");
	WI_TEST_ASSERT_TRUE(S_ISDIR(sb.mode), "");
	WI_TEST_ASSERT_EQUAL_INSTANCES(wi_fs_real_path_for_path(link), folder, "");
	WI_TEST_ASSERT_EQUAL_INSTANCES(_wi_test_windows_contents(wi_string_by_appending_path_component(link, WI_STR("file"))), WI_STR("text"), "");
	WI_TEST_ASSERT_TRUE(wi_fs_delete_path(link), "%m");
	WI_TEST_ASSERT_FALSE(_wi_test_windows_exists(link), "");
	WI_TEST_ASSERT_TRUE(_wi_test_windows_exists(wi_string_by_appending_path_component(folder, WI_STR("file"))), "%m");
	WI_TEST_ASSERT_TRUE(wi_fs_delete_path(path), "%m");
}



static wi_string_t * _wi_test_windows_rights(wi_string_t *path) {
	PSECURITY_DESCRIPTOR	descriptor;
	wi_string_t				*string;
	wchar_t					wide[2 * MAX_PATH];
	char					*rights;

	_wi_test_windows_wide_path(path, L"", wide);
	wide[wcslen(wide) - 1] = 0;

	WI_TEST_ASSERT_EQUALS(GetNamedSecurityInfoW(wide, SE_FILE_OBJECT, DACL_SECURITY_INFORMATION, NULL, NULL, NULL, NULL, &descriptor), 0U, "");

	ConvertSecurityDescriptorToStringSecurityDescriptorA(descriptor, SDDL_REVISION_1, DACL_SECURITY_INFORMATION, &rights, NULL);
	string = wi_string_with_cstring(rights);
	LocalFree(rights);
	LocalFree(descriptor);

	return string;
}



static wi_string_t * _wi_test_windows_user(void) {
	union {
		TOKEN_USER		user;
		BYTE			bytes[sizeof(TOKEN_USER) + SECURITY_MAX_SID_SIZE];
	} token_user;
	wi_string_t			*string;
	HANDLE				token;
	DWORD				length;
	char				*user;

	WI_TEST_ASSERT_TRUE(OpenProcessToken(GetCurrentProcess(), TOKEN_QUERY, &token), "");
	WI_TEST_ASSERT_TRUE(GetTokenInformation(token, TokenUser, &token_user, sizeof(token_user), &length), "");

	ConvertSidToStringSidA(token_user.user.User.Sid, &user);
	string = wi_string_with_cstring(user);
	LocalFree(user);
	CloseHandle(token);

	return string;
}



void wi_test_windows_private_files(void) {
	wi_string_t		*path, *file, *user;

	user	= _wi_test_windows_user();
	path	= _wi_test_windows_folder();
	file	= wi_string_by_appending_path_component(path, WI_STR("file"));

	WI_TEST_ASSERT_TRUE(wi_string_has_prefix(_wi_test_windows_rights(path), WI_STR("D:P")), "%@", _wi_test_windows_rights(path));
	WI_TEST_ASSERT_TRUE(wi_string_write_to_file(WI_STR("text"), file), "%m");
	WI_TEST_ASSERT_TRUE(wi_fs_set_mode_for_path(file, 0600), "%m");
	WI_TEST_ASSERT_EQUAL_INSTANCES(_wi_test_windows_rights(file), wi_string_with_format(WI_STR("D:PAI(A;;FA;;;%@)(A;;FA;;;SY)(A;;FA;;;BA)"), user), "");
	WI_TEST_ASSERT_TRUE(wi_fs_set_mode_for_path(file, 0644), "%m");
	WI_TEST_ASSERT_FALSE(wi_string_has_prefix(_wi_test_windows_rights(file), WI_STR("D:P")), "");
	WI_TEST_ASSERT_EQUAL_INSTANCES(_wi_test_windows_contents(file), WI_STR("text"), "");

	/* what is created in a private folder is as private, and accessible */
	WI_TEST_ASSERT_TRUE(wi_fs_set_mode_for_path(path, 0755), "%m");
	WI_TEST_ASSERT_TRUE(wi_fs_set_mode_for_path(path, 0700), "%m");

	file = wi_string_by_appending_path_component(path, WI_STR("other"));

	WI_TEST_ASSERT_TRUE(wi_string_write_to_file(WI_STR("text"), file), "%m");
	WI_TEST_ASSERT_EQUAL_INSTANCES(_wi_test_windows_rights(file), wi_string_with_format(WI_STR("D:AI(A;ID;FA;;;%@)(A;ID;FA;;;SY)(A;ID;FA;;;BA)"), user), "");
	WI_TEST_ASSERT_EQUAL_INSTANCES(_wi_test_windows_contents(file), WI_STR("text"), "");
	WI_TEST_ASSERT_TRUE(wi_fs_delete_path(path), "%m");
}



static void _wi_test_windows_set_rights(wi_string_t *path, const char *rights) {
	PSECURITY_DESCRIPTOR	descriptor;
	PACL					acl;
	BOOL					present, defaulted;
	wchar_t					wide[2 * MAX_PATH];

	_wi_test_windows_wide_path(path, L"", wide);
	wide[wcslen(wide) - 1] = 0;

	WI_TEST_ASSERT_TRUE(ConvertStringSecurityDescriptorToSecurityDescriptorA(rights, SDDL_REVISION_1, &descriptor, NULL), "");
	WI_TEST_ASSERT_TRUE(GetSecurityDescriptorDacl(descriptor, &present, &acl, &defaulted), "");
	WI_TEST_ASSERT_EQUALS(SetNamedSecurityInfoW(wide, SE_FILE_OBJECT, DACL_SECURITY_INFORMATION | PROTECTED_DACL_SECURITY_INFORMATION, NULL, NULL, acl, NULL), (DWORD) ERROR_SUCCESS, "");
	LocalFree(descriptor);
}



/* Either right is enough to replace a file: to delete it, or to delete what is in the folder. */

void wi_test_windows_replaceable_files(void) {
	wi_string_t		*path, *file;
	const char		*cpath;
	HANDLE			token, restricted;

	path	= _wi_test_windows_folder();
	file	= wi_string_by_appending_path_component(path, WI_STR("file"));
	cpath	= wi_string_cstring(file);

	/* an administrator who may restore backups can replace everything */
	WI_TEST_ASSERT_TRUE(OpenProcessToken(GetCurrentProcess(), TOKEN_DUPLICATE | TOKEN_QUERY | TOKEN_IMPERSONATE | TOKEN_ASSIGN_PRIMARY, &token), "");
	WI_TEST_ASSERT_TRUE(CreateRestrictedToken(token, DISABLE_MAX_PRIVILEGE, 0, NULL, 0, NULL, 0, NULL, &restricted), "");
	WI_TEST_ASSERT_TRUE(ImpersonateLoggedOnUser(restricted), "");

	WI_TEST_ASSERT_TRUE(wi_string_write_to_file(WI_STR("text"), file), "%m");
	WI_TEST_ASSERT_EQUALS(faccessat(AT_FDCWD, cpath, W_OK, AT_EACCESS), 0, "%m");

	/* everything but DELETE, in a folder with everything but FILE_DELETE_CHILD */
	_wi_test_windows_set_rights(file, "D:P(A;;0x1e01ff;;;WD)");
	WI_TEST_ASSERT_EQUALS(faccessat(AT_FDCWD, cpath, W_OK, AT_EACCESS), 0, "%m");
	_wi_test_windows_set_rights(path, "D:P(A;;0x1f01bf;;;WD)");
	WI_TEST_ASSERT_EQUALS(faccessat(AT_FDCWD, wi_string_cstring(path), W_OK, AT_EACCESS), 0, "%m");
	WI_TEST_ASSERT_EQUALS(faccessat(AT_FDCWD, cpath, W_OK, AT_EACCESS), -1, "");
	WI_TEST_ASSERT_EQUALS(errno, EACCES, "");
	WI_TEST_ASSERT_EQUALS(faccessat(AT_FDCWD, cpath, R_OK, AT_EACCESS), 0, "%m");

	_wi_test_windows_set_rights(file, "D:P(A;;FA;;;WD)");
	WI_TEST_ASSERT_EQUALS(faccessat(AT_FDCWD, cpath, W_OK, AT_EACCESS), 0, "%m");
	WI_TEST_ASSERT_TRUE(wi_fs_delete_path(path), "%m");

	RevertToSelf();
	CloseHandle(restricted);
	CloseHandle(token);
}



void wi_test_windows_files_of_other_libraries(void) {
	wi_string_t		*path, *file, *private_rights, *rights;
	wchar_t			wide[2 * MAX_PATH];
	HANDLE			handle;

	path			= _wi_test_windows_folder();
	file			= wi_string_by_appending_path_component(path, WI_STR("file"));
	private_rights	= wi_string_with_format(WI_STR("D:P(A;;FA;;;%@)(A;;FA;;;SY)(A;;FA;;;BA)"), _wi_test_windows_user());

	_wi_test_windows_wide_path(path, L"file", wide);
	handle = wi_windows_create_private_file(wide, GENERIC_WRITE, 0, NULL, OPEN_EXISTING, 0, NULL);
	WI_TEST_ASSERT_TRUE(handle == INVALID_HANDLE_VALUE && GetLastError() == ERROR_FILE_NOT_FOUND, "");

	handle = wi_windows_create_private_file(wide, GENERIC_WRITE, 0, NULL, OPEN_ALWAYS, 0, NULL);
	WI_TEST_ASSERT_TRUE(handle != INVALID_HANDLE_VALUE, "");
	CloseHandle(handle);
	WI_TEST_ASSERT_EQUAL_INSTANCES(_wi_test_windows_rights(file), private_rights, "");

	/* what is there already keeps its rights */
	WI_TEST_ASSERT_TRUE(wi_fs_set_mode_for_path(file, 0644), "%m");
	rights = _wi_test_windows_rights(file);
	handle = wi_windows_create_private_file(wide, GENERIC_WRITE, 0, NULL, OPEN_ALWAYS, 0, NULL);
	WI_TEST_ASSERT_TRUE(handle != INVALID_HANDLE_VALUE, "");
	CloseHandle(handle);
	WI_TEST_ASSERT_EQUAL_INSTANCES(_wi_test_windows_rights(file), rights, "");
	WI_TEST_ASSERT_TRUE(wi_fs_delete_path(path), "%m");
}



/* What the server creates with the rights of an administrator, the same user must be able to use without them. */

void wi_test_windows_without_administrator(void) {
	BYTE					bytes[SECURITY_MAX_SID_SIZE];
	SID_AND_ATTRIBUTES		administrators = { bytes, 0 };
	wi_string_t				*path, *file;
	wchar_t					wide[2 * MAX_PATH];
	HANDLE					token, restricted;
	DWORD					length = sizeof(bytes), result;

	path	= _wi_test_windows_folder();
	file	= wi_string_by_appending_path_component(path, WI_STR("file"));

	WI_TEST_ASSERT_TRUE(wi_string_write_to_file(WI_STR("text"), file), "%m");
	WI_TEST_ASSERT_TRUE(wi_fs_set_mode_for_path(file, 0600), "%m");
	WI_TEST_ASSERT_TRUE(CreateWellKnownSid(WinBuiltinAdministratorsSid, NULL, bytes, &length), "");

	/* as Windows makes it the owner for an administrator, which it only allows to one */
	_wi_test_windows_wide_path(path, L"file", wide);
	result = SetNamedSecurityInfoW(wide, SE_FILE_OBJECT, OWNER_SECURITY_INFORMATION, bytes, NULL, NULL, NULL);

	if(result == ERROR_INVALID_OWNER) {
		WI_TEST_ASSERT_TRUE(wi_fs_delete_path(path), "%m");

		return;
	}

	WI_TEST_ASSERT_EQUALS(result, (DWORD) ERROR_SUCCESS, "");
	_wi_test_windows_wide_path(path, L"", wide);
	wide[wcslen(wide) - 1] = 0;
	WI_TEST_ASSERT_EQUALS(SetNamedSecurityInfoW(wide, SE_FILE_OBJECT, OWNER_SECURITY_INFORMATION, bytes, NULL, NULL, NULL), (DWORD) ERROR_SUCCESS, "");

	WI_TEST_ASSERT_TRUE(OpenProcessToken(GetCurrentProcess(), TOKEN_DUPLICATE | TOKEN_QUERY | TOKEN_IMPERSONATE | TOKEN_ASSIGN_PRIMARY, &token), "");
	WI_TEST_ASSERT_TRUE(CreateRestrictedToken(token, DISABLE_MAX_PRIVILEGE, 1, &administrators, 0, NULL, 0, NULL, &restricted), "");
	WI_TEST_ASSERT_TRUE(ImpersonateLoggedOnUser(restricted), "");

	WI_TEST_ASSERT_EQUAL_INSTANCES(_wi_test_windows_contents(file), WI_STR("text"), "");
	WI_TEST_ASSERT_TRUE(wi_string_write_to_file(WI_STR("changed"), file), "%m");
	WI_TEST_ASSERT_TRUE(wi_fs_set_mode_for_path(file, 0600), "%m");
	WI_TEST_ASSERT_TRUE(wi_fs_delete_path(path), "%m");

	RevertToSelf();
	CloseHandle(restricted);
	CloseHandle(token);
}



void wi_test_windows_free_space(void) {
	wi_string_t			*path;
	wi_fs_statfs_t		sfb;

	path = wi_string_by_appending_path_component(_wi_test_windows_folder(), WI_STR("file"));

	WI_TEST_ASSERT_TRUE(wi_string_write_to_file(WI_STR("text"), path), "%m");
	WI_TEST_ASSERT_TRUE(wi_fs_statfs_path(path, &sfb), "%m");
	WI_TEST_ASSERT_TRUE(sfb.bavail > 0 && sfb.blocks >= sfb.bavail, "");
	WI_TEST_ASSERT_TRUE(wi_fs_delete_path(wi_string_by_deleting_last_path_component(path)), "%m");
}



void wi_test_windows_signals(void) {
	HANDLE		event;
	char		name[64];

	wi_thread_block_signals(SIGHUP, SIGTERM, 0);

	snprintf(name, sizeof(name), "Global\\libwired-%lu-%d", GetCurrentProcessId(), SIGHUP);
	event = OpenEventA(EVENT_MODIFY_STATE, FALSE, name);

	WI_TEST_ASSERT_TRUE(event != NULL, "");

	/* before anybody waits */
	SetEvent(event);
	CloseHandle(event);

	WI_TEST_ASSERT_EQUALS(wi_thread_wait_for_signals(SIGHUP, SIGTERM, 0), SIGHUP, "");
}



/* a thread that begins to wait after the socket was shut down has to notice it as well, but not the next socket with its number */

void wi_test_windows_shut_sockets(void) {
	wi_socket_t				*listen_socket, *socket, *peer;
	wi_address_t			*address;
	wi_time_interval_t		interval;
	int						i;

	listen_socket = wi_socket_with_address(wi_autorelease(wi_address_init_with_ipv4_address(wi_address_alloc(), htonl(INADDR_LOOPBACK))), WI_SOCKET_TCP);
	WI_TEST_ASSERT_TRUE(wi_socket_listen(listen_socket), "%m");

	for(i = 0; i < 20; i++) {
		socket = wi_socket_with_address(wi_socket_address(listen_socket), WI_SOCKET_TCP);
		WI_TEST_ASSERT_TRUE(wi_socket_connect(socket, 5.0), "%m");
		peer = wi_socket_accept(listen_socket, 5.0, &address);
		WI_TEST_ASSERT_NOT_NULL(peer, "%m");
		wi_socket_set_direction(socket, WI_SOCKET_READ);

		WI_TEST_ASSERT_EQUALS(wi_socket_wait(socket, 0.02), WI_SOCKET_TIMEOUT, "");
		WI_TEST_ASSERT_EQUALS(shutdown(wi_socket_descriptor(socket), SHUT_RDWR), 0, "");

		interval = wi_time_interval();
		WI_TEST_ASSERT_EQUALS(wi_socket_wait(socket, 3.0), WI_SOCKET_READY, "");
		WI_TEST_ASSERT_EQUALS(wi_socket_wait(socket, 3.0), WI_SOCKET_READY, "");
		WI_TEST_ASSERT_TRUE(wi_time_interval() - interval < 1.0, "");

		wi_socket_close(socket);
		wi_socket_close(peer);
	}
}
