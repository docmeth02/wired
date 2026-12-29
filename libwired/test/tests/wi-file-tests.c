/* $Id$ */

/*
 *  Copyright (c) 2007-2009 Axel Andersson
 *  All rights reserved.
 *
 *  Redistribution and use in source and binary forms, with or without
 *  modification, are permitted provided that the following conditions
 *  are met:
 *  1. Redistributions of source code must retain the above copyright
 *     notice, this list of conditions and the following disclaimer.
 *  2. Redistributions in binary form must reproduce the above copyright
 *     notice, this list of conditions and the following disclaimer in the
 *     documentation and/or other materials provided with the distribution.
 *
 * THIS SOFTWARE IS PROVIDED BY THE AUTHOR ``AS IS'' AND ANY EXPRESS OR
 * IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO, THE IMPLIED
 * WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR PURPOSE ARE
 * DISCLAIMED.  IN NO EVENT SHALL THE AUTHOR BE LIABLE FOR ANY DIRECT,
 * INDIRECT, INCIDENTAL, SPECIAL, EXEMPLARY, OR CONSEQUENTIAL DAMAGES
 * (INCLUDING, BUT NOT LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR
 * SERVICES; LOSS OF USE, DATA, OR PROFITS; OR BUSINESS INTERRUPTION)
 * HOWEVER CAUSED AND ON ANY THEORY OF LIABILITY, WHETHER IN CONTRACT,
 * STRICT LIABILITY, OR TORT (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN
 * ANY WAY OUT OF THE USE OF THIS SOFTWARE, EVEN IF ADVISED OF THE
 * POSSIBILITY OF SUCH DAMAGE.
 */

#include <sys/resource.h>
#include <errno.h>
#include <signal.h>
#include <string.h>
#include <unistd.h>
#include <wired/wired.h>

WI_TEST_EXPORT void						wi_test_fs_temporary_path(void);
WI_TEST_EXPORT void						wi_test_fs_delete_links(void);
WI_TEST_EXPORT void						wi_test_fs_rename_without_replacing(void);
WI_TEST_EXPORT void						wi_test_fs_copy(void);
WI_TEST_EXPORT void						wi_test_fs_copy_existing(void);
WI_TEST_EXPORT void						wi_test_fs_copy_failure(void);
WI_TEST_EXPORT void						wi_test_fs_copy_to_same_name(void);
WI_TEST_EXPORT void						wi_test_file_read(void);
WI_TEST_EXPORT void						wi_test_file_read_to_string(void);
WI_TEST_EXPORT void						wi_test_file_read_failure(void);
WI_TEST_EXPORT void						wi_test_file_descriptors(void);


#define _WI_TEST_FS_COPIES				8

static wi_string_t *					_wi_test_fs_folder(void);
static wi_string_t *					_wi_test_fs_contents(wi_string_t *);

#ifdef WI_PTHREADS
static void								_wi_test_fs_copy_thread(wi_runtime_instance_t *);

static wi_condition_lock_t				*_wi_test_fs_copy_lock;
static wi_uinteger_t					_wi_test_fs_copies;
#endif



void wi_test_file_read(void) {
	wi_file_t	*file;
	
	file = wi_file_temporary_file();
	
	wi_file_write_format(file, WI_STR("hello world"));
	wi_file_seek(file, 0);
	
	WI_TEST_ASSERT_EQUAL_INSTANCES(wi_file_read(file, 5), WI_STR("hello"), "");
	WI_TEST_ASSERT_EQUAL_INSTANCES(wi_file_read(file, WI_FILE_BUFFER_SIZE * 2), WI_STR(" world"), "");
	WI_TEST_ASSERT_NULL(wi_file_read(file, 1), "");
}



void wi_test_file_read_to_string(void) {
	wi_file_t				*file;
	wi_mutable_string_t		*string;
	wi_uinteger_t			i;
	
	/* one string whose separator is split between two buffers, and one with a NUL in it */
	string = wi_mutable_string();
	
	for(i = 0; i < WI_FILE_BUFFER_SIZE - 1; i++)
		wi_mutable_string_append_cstring(string, "a");
	
	file = wi_file_temporary_file();
	wi_file_write_format(file, WI_STR("%@"), string);
	wi_file_write_buffer(file, "--b\0c----d", 10);
	wi_file_seek(file, 0);
	
	WI_TEST_ASSERT_EQUAL_INSTANCES(wi_file_read_to_string(file, WI_STR("--")), string, "");
	WI_TEST_ASSERT_EQUAL_INSTANCES(wi_file_read_to_string(file, WI_STR("--")), wi_string_with_bytes("b\0c", 3), "");
	WI_TEST_ASSERT_EQUAL_INSTANCES(wi_file_read_to_string(file, WI_STR("--")), WI_STR(""), "");
	WI_TEST_ASSERT_EQUAL_INSTANCES(wi_file_read_to_string(file, WI_STR("--")), WI_STR("d"), "");
	WI_TEST_ASSERT_NULL(wi_file_read_to_string(file, WI_STR("--")), "");
}



void wi_test_file_read_failure(void) {
	wi_file_t	*file;
	
	/* reading a directory fails */
	file = wi_file_for_reading(WI_STR(WI_TEST_FOLDER));
	
	WI_TEST_ASSERT_NOT_NULL(file, "%m");
	WI_TEST_ASSERT_EQUALS(wi_string_length(wi_file_read_to_end_of_file(file)), 0U, "");
	WI_TEST_ASSERT_NULL(wi_file_read_line(file), "");
}



void wi_test_file_descriptors(void) {
	wi_file_t	*file;
	
	/* a file that was never opened has no descriptor to close */
	file = wi_file_alloc();
	WI_TEST_ASSERT_EQUALS(wi_file_descriptor(file), -1, "");
	wi_release(file);
}



void wi_test_fs_delete_links(void) {
	wi_string_t		*path, *outside, *file;
	
	/* relative paths, as the server uses them */
	WI_TEST_ASSERT_TRUE(wi_fs_change_directory(WI_STR(WI_TEST_FOLDER)), "%m");
	
	path	= wi_fs_temporary_path_with_template(WI_STR("libwired-tests.XXXXXXXX"));
	outside	= wi_fs_temporary_path_with_template(WI_STR(WI_TEST_FOLDER "/libwired-tests.XXXXXXXX"));
	file	= wi_string_by_appending_path_component(outside, WI_STR("file"));
	
	WI_TEST_ASSERT_TRUE(wi_fs_create_directory(path, 0777), "%m");
	WI_TEST_ASSERT_TRUE(wi_fs_create_directory(outside, 0777), "%m");
	WI_TEST_ASSERT_TRUE(wi_string_write_to_file(WI_STR("hello"), file), "%m");
	WI_TEST_ASSERT_TRUE(wi_string_write_to_file(WI_STR("hello"), wi_string_by_appending_path_component(path, WI_STR("file"))), "%m");
	WI_TEST_ASSERT_TRUE(wi_fs_create_directory(wi_string_by_appending_path_component(path, WI_STR("folder")), 0777), "%m");
	WI_TEST_ASSERT_TRUE(wi_string_write_to_file(WI_STR("hello"), wi_string_by_appending_path_component(path, WI_STR("folder/file"))), "%m");
	WI_TEST_ASSERT_TRUE(wi_fs_symlink_path(outside, wi_string_by_appending_path_component(path, WI_STR("link"))), "%m");
	
	WI_TEST_ASSERT_TRUE(wi_fs_delete_path(path), "%m");
	WI_TEST_ASSERT_FALSE(wi_fs_path_exists(path, NULL), "");
	WI_TEST_ASSERT_TRUE(wi_fs_path_exists(file, NULL), "");
	WI_TEST_ASSERT_TRUE(wi_fs_delete_path(outside), "%m");
}



void wi_test_fs_temporary_path(void) {
	wi_string_t		*path1, *path2;
	
	path1 = wi_fs_temporary_path_with_template(WI_STR(WI_TEST_FOLDER "/X.libwired-tests.XXXXXXXX"));
	path2 = wi_fs_temporary_path_with_template(WI_STR(WI_TEST_FOLDER "/X.libwired-tests.XXXXXXXX"));
	
	WI_TEST_ASSERT_EQUALS(wi_string_length(path1), strlen(WI_TEST_FOLDER) + 26, "");
	WI_TEST_ASSERT_TRUE(wi_string_has_prefix(path1, WI_STR(WI_TEST_FOLDER "/X.libwired-tests.")), "");
	WI_TEST_ASSERT_FALSE(wi_is_equal(path1, path2), "");
	WI_TEST_ASSERT_FALSE(wi_fs_path_exists(path1, NULL), "");
	
	/* nothing to replace, and the path exists */
	WI_TEST_ASSERT_NULL(wi_fs_temporary_path_with_template(WI_STR(WI_TEST_FOLDER)), "");
#ifndef _WIN32
	WI_TEST_ASSERT_NULL(wi_fs_temporary_path_with_template(WI_STR("/dev/null/XXXXXXXX")), "");
#endif
}



static wi_string_t * _wi_test_fs_folder(void) {
	wi_string_t		*path;
	
	path = wi_fs_temporary_path_with_template(WI_STR(WI_TEST_FOLDER "/libwired-tests.XXXXXXXX"));
	
	WI_TEST_ASSERT_TRUE(wi_fs_create_directory(path, 0700), "%m");
	
	return path;
}



static wi_string_t * _wi_test_fs_contents(wi_string_t *path) {
	return wi_autorelease(wi_string_init_with_contents_of_file(wi_string_alloc(), path));
}



void wi_test_fs_rename_without_replacing(void) {
	wi_string_t		*path, *a, *b;
	
	path	= _wi_test_fs_folder();
	a		= wi_string_by_appending_path_component(path, WI_STR("a"));
	b		= wi_string_by_appending_path_component(path, WI_STR("b"));
	
	wi_string_write_to_file(WI_STR("a"), a);
	
	WI_TEST_ASSERT_TRUE(wi_fs_rename_path_without_replacing(a, b), "%m");
	
	wi_string_write_to_file(WI_STR("another"), a);
	
	WI_TEST_ASSERT_FALSE(wi_fs_rename_path_without_replacing(a, b), "");
	WI_TEST_ASSERT_EQUALS(wi_error_code(), EEXIST, "");
	WI_TEST_ASSERT_EQUAL_INSTANCES(_wi_test_fs_contents(a), WI_STR("another"), "");
	WI_TEST_ASSERT_EQUAL_INSTANCES(_wi_test_fs_contents(b), WI_STR("a"), "");
	WI_TEST_ASSERT_TRUE(wi_fs_delete_path(path), "%m");
}



void wi_test_fs_copy(void) {
	wi_string_t		*path, *from, *to;
	
	path	= _wi_test_fs_folder();
	from	= wi_string_by_appending_path_component(path, WI_STR("from"));
	to		= wi_string_by_appending_path_component(path, WI_STR("to"));
	
	wi_fs_create_directory(from, 0700);
	wi_fs_create_directory(wi_string_by_appending_path_component(from, WI_STR("folder")), 0700);
	wi_string_write_to_file(WI_STR("a"), wi_string_by_appending_path_component(from, WI_STR("a")));
	wi_string_write_to_file(WI_STR("b"), wi_string_by_appending_path_component(from, WI_STR("folder/b")));
	
	WI_TEST_ASSERT_TRUE(wi_fs_copy_path(from, to), "%m");
	WI_TEST_ASSERT_EQUAL_INSTANCES(_wi_test_fs_contents(wi_string_by_appending_path_component(to, WI_STR("a"))), WI_STR("a"), "");
	WI_TEST_ASSERT_EQUAL_INSTANCES(_wi_test_fs_contents(wi_string_by_appending_path_component(to, WI_STR("folder/b"))), WI_STR("b"), "");
	WI_TEST_ASSERT_EQUALS(wi_array_count(wi_fs_directory_contents_at_path(path)), 2U, "");
	
	/* a path without a folder */
	WI_TEST_ASSERT_TRUE(wi_fs_change_directory(path), "%m");
	WI_TEST_ASSERT_TRUE(wi_fs_copy_path(WI_STR("from/a"), WI_STR("c")), "%m");
	WI_TEST_ASSERT_EQUAL_INSTANCES(_wi_test_fs_contents(wi_string_by_appending_path_component(path, WI_STR("c"))), WI_STR("a"), "");
	WI_TEST_ASSERT_TRUE(wi_fs_change_directory(WI_STR(WI_TEST_FOLDER)), "%m");
	WI_TEST_ASSERT_TRUE(wi_fs_delete_path(path), "%m");
}



void wi_test_fs_copy_existing(void) {
	wi_string_t		*path, *a, *b, *link;
	
	path	= _wi_test_fs_folder();
	a		= wi_string_by_appending_path_component(path, WI_STR("a"));
	b		= wi_string_by_appending_path_component(path, WI_STR("b"));
	link	= wi_string_by_appending_path_component(path, WI_STR("link"));
	
	wi_string_write_to_file(WI_STR("a"), a);
	wi_string_write_to_file(WI_STR("b"), b);
	wi_fs_symlink_path(WI_STR("nowhere"), link);
	
	WI_TEST_ASSERT_FALSE(wi_fs_copy_path(a, b), "");
	WI_TEST_ASSERT_EQUALS(wi_error_code(), EEXIST, "");
	WI_TEST_ASSERT_EQUAL_INSTANCES(_wi_test_fs_contents(b), WI_STR("b"), "");
	
	/* a link that leads nowhere is also something */
	WI_TEST_ASSERT_FALSE(wi_fs_copy_path(a, link), "");
	WI_TEST_ASSERT_EQUALS(wi_error_code(), EEXIST, "");
	WI_TEST_ASSERT_EQUALS(wi_array_count(wi_fs_directory_contents_at_path(path)), 3U, "");
	WI_TEST_ASSERT_TRUE(wi_fs_delete_path(path), "%m");
}



void wi_test_fs_copy_failure(void) {
#ifndef _WIN32
	wi_string_t			*path, *from, *to, *link;
	wi_mutable_string_t	*string;
	struct rlimit		limit, old_limit;
	
	path	= _wi_test_fs_folder();
	from	= wi_string_by_appending_path_component(path, WI_STR("from"));
	to		= wi_string_by_appending_path_component(path, WI_STR("to"));
	link	= wi_string_by_appending_path_component(path, WI_STR("link"));
	
	/* a folder can be opened, but not read like a file */
	wi_fs_create_directory(from, 0700);
	wi_fs_symlink_path(from, link);
	
	WI_TEST_ASSERT_FALSE(wi_fs_copy_path(link, to), "");
	WI_TEST_ASSERT_EQUALS(wi_error_code(), EISDIR, "");
	WI_TEST_ASSERT_FALSE(wi_fs_lstat_path(to, NULL), "");
	
	/* the target is full, in the middle of a buffer */
	string = wi_mutable_string();
	
	while(wi_string_length(string) < 100000)
		wi_mutable_string_append_cstring(string, "0123456789");
	
	wi_string_write_to_file(string, wi_string_by_appending_path_component(from, WI_STR("file")));
	
	signal(SIGXFSZ, SIG_IGN);
	getrlimit(RLIMIT_FSIZE, &old_limit);
	limit			= old_limit;
	limit.rlim_cur	= 50000;
	setrlimit(RLIMIT_FSIZE, &limit);
	
	WI_TEST_ASSERT_FALSE(wi_fs_copy_path(from, to), "");
	WI_TEST_ASSERT_EQUALS(wi_error_code(), EFBIG, "");
	
	setrlimit(RLIMIT_FSIZE, &old_limit);
	signal(SIGXFSZ, SIG_DFL);
	
	/* a file in the folder can't be read */
	WI_TEST_ASSERT_TRUE(wi_fs_set_mode_for_path(wi_string_by_appending_path_component(from, WI_STR("file")), 0), "%m");
	
	if(geteuid() != 0) {
		WI_TEST_ASSERT_FALSE(wi_fs_copy_path(from, to), "");
		WI_TEST_ASSERT_EQUALS(wi_error_code(), EACCES, "");
	}
	
	/* nothing is left behind */
	WI_TEST_ASSERT_EQUALS(wi_array_count(wi_fs_directory_contents_at_path(path)), 2U, "");
	WI_TEST_ASSERT_TRUE(wi_fs_delete_path(path), "%m");
#endif
}



void wi_test_fs_copy_to_same_name(void) {
#ifdef WI_PTHREADS
	wi_string_t			*path, *from, *to;
	wi_mutable_string_t	*string;
	wi_uinteger_t		i, round;
	char				byte;
	
	path					= _wi_test_fs_folder();
	to						= wi_string_by_appending_path_component(path, WI_STR("to"));
	_wi_test_fs_copy_lock	= wi_condition_lock_init_with_condition(wi_condition_lock_alloc(), 0);
	
	for(i = 0; i < _WI_TEST_FS_COPIES; i++) {
		string	= wi_mutable_string();
		byte	= 'a' + i;
		
		while(wi_string_length(string) < 100000)
			wi_mutable_string_append_bytes(string, &byte, 1);
		
		wi_string_write_to_file(string, wi_string_by_appending_path_component(path, wi_string_with_format(WI_STR("%lu"), i)));
	}
	
	for(round = 0; round < 10; round++) {
		_wi_test_fs_copies = 0;
		
		wi_condition_lock_lock(_wi_test_fs_copy_lock);
		wi_condition_lock_unlock_with_condition(_wi_test_fs_copy_lock, 0);
		
		for(i = 0; i < _WI_TEST_FS_COPIES; i++) {
			from = wi_string_by_appending_path_component(path, wi_string_with_format(WI_STR("%lu"), i));
			
			WI_TEST_ASSERT_TRUE(wi_thread_create_thread(_wi_test_fs_copy_thread, wi_array_with_data(from, to, NULL)), "%m");
		}
		
		WI_TEST_ASSERT_TRUE(wi_condition_lock_lock_when_condition(_wi_test_fs_copy_lock, _WI_TEST_FS_COPIES, 30.0), "%m");
		wi_condition_lock_unlock(_wi_test_fs_copy_lock);
		
		/* one of them is there, completely, and only that one was reported as a success */
		string = wi_autorelease(wi_mutable_copy(_wi_test_fs_contents(to)));
		
		WI_TEST_ASSERT_EQUALS(_wi_test_fs_copies, 1U, "");
		WI_TEST_ASSERT_EQUALS(wi_string_length(string), 100000U, "");
		WI_TEST_ASSERT_EQUALS(wi_string_character_at_index(string, 0), wi_string_character_at_index(string, 99999), "");
		WI_TEST_ASSERT_EQUALS(wi_array_count(wi_fs_directory_contents_at_path(path)), _WI_TEST_FS_COPIES + 1U, "");
		WI_TEST_ASSERT_TRUE(wi_fs_delete_path(to), "%m");
	}
	
	wi_release(_wi_test_fs_copy_lock);
	
	WI_TEST_ASSERT_TRUE(wi_fs_delete_path(path), "%m");
#endif
}



#ifdef WI_PTHREADS

static void _wi_test_fs_copy_thread(wi_runtime_instance_t *argument) {
	wi_pool_t		*pool;
	wi_boolean_t	result;
	
	pool	= wi_pool_init(wi_pool_alloc());
	result	= wi_fs_copy_path(WI_ARRAY(argument, 0), WI_ARRAY(argument, 1));
	
	wi_condition_lock_lock(_wi_test_fs_copy_lock);
	
	if(result)
		_wi_test_fs_copies++;
	
	wi_condition_lock_unlock_with_condition(_wi_test_fs_copy_lock, wi_condition_lock_condition(_wi_test_fs_copy_lock) + 1);
	
	wi_release(pool);
}

#endif
