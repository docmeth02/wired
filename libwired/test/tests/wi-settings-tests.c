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

#include <wired/wired.h>

WI_TEST_EXPORT void						wi_test_settings(void);
WI_TEST_EXPORT void						wi_test_settings_equal_signs(void);
WI_TEST_EXPORT void						wi_test_settings_unknown(void);
WI_TEST_EXPORT void						wi_test_settings_zero_bytes(void);
WI_TEST_EXPORT void						wi_test_settings_reload(void);
WI_TEST_EXPORT void						wi_test_settings_invalid(void);
WI_TEST_EXPORT void						wi_test_settings_sizes(void);
WI_TEST_EXPORT void						wi_test_settings_booleans(void);
WI_TEST_EXPORT void						wi_test_settings_empty_values(void);
WI_TEST_EXPORT void						wi_test_config_equal_signs(void);


static void								_wi_test_settings_read(wi_string_t *);
static void								_wi_test_settings_read_with_settings(wi_string_t *, wi_settings_t *);

static wi_boolean_t						_wi_test_settings_register;
static gid_t							_wi_test_settings_group;
static wi_time_interval_t				_wi_test_settings_idletime;
static wi_uinteger_t					_wi_test_settings_limit;
static wi_string_t						*_wi_test_settings_name;
static wi_uinteger_t					_wi_test_settings_port;
static wi_regexp_t						*_wi_test_settings_regexp;
static uid_t							_wi_test_settings_user;
static wi_uinteger_t					_wi_test_settings_size;
static wi_string_t						*_wi_test_settings_users;

static wi_settings_spec_t				_wi_test_settings_spec[] = {
	{ "group",		WI_SETTINGS_GROUP,		&_wi_test_settings_group },
	{ "idle time",	WI_SETTINGS_TIME_INTERVAL,	&_wi_test_settings_idletime },
	{ "limit",		WI_SETTINGS_NUMBER,		&_wi_test_settings_limit },
	{ "name",		WI_SETTINGS_STRING,		&_wi_test_settings_name },
	{ "port",		WI_SETTINGS_PORT,		&_wi_test_settings_port },
	{ "regexp",		WI_SETTINGS_REGEXP,		&_wi_test_settings_regexp },
	{ "register",	WI_SETTINGS_BOOL,		&_wi_test_settings_register },
	{ "size",		WI_SETTINGS_SIZE,		&_wi_test_settings_size },
	{ "user",		WI_SETTINGS_USER,		&_wi_test_settings_user },
	{ "users",		WI_SETTINGS_PATH,		&_wi_test_settings_users,	"etc/users" }
};



static void _wi_test_settings_read(wi_string_t *string) {
	_wi_test_settings_read_with_settings(string, wi_autorelease(wi_settings_init_with_spec(wi_settings_alloc(),
		_wi_test_settings_spec, WI_ARRAY_SIZE(_wi_test_settings_spec))));
}



static void _wi_test_settings_read_with_settings(wi_string_t *string, wi_settings_t *settings) {
	wi_settings_config_path = wi_fs_temporary_path_with_template(WI_STR(WI_TEST_FOLDER "/libwired-tests.XXXXXXXX"));
	
	WI_TEST_ASSERT_TRUE(wi_string_write_to_file(string, wi_settings_config_path), "%m");
	WI_TEST_ASSERT_TRUE(wi_settings_read_file(settings), "%m");
	WI_TEST_ASSERT_TRUE(wi_fs_delete_path(wi_settings_config_path), "%m");
}



void wi_test_settings(void) {
	_wi_test_settings_read(WI_STR("# comment\n\nname = hello world\nport = http\nregexp = /a/\nregexp = /b/\n"));
	
	WI_TEST_ASSERT_EQUAL_INSTANCES(_wi_test_settings_name, WI_STR("hello world"), "");
	WI_TEST_ASSERT_EQUALS(_wi_test_settings_port, 80U, "");
	WI_TEST_ASSERT_EQUAL_INSTANCES(wi_regexp_string(_wi_test_settings_regexp), WI_STR("/b/"), "");
}



void wi_test_settings_equal_signs(void) {
	_wi_test_settings_read(WI_STR("name = http://localhost/?a=b&c=d\n"));
	WI_TEST_ASSERT_EQUAL_INSTANCES(_wi_test_settings_name, WI_STR("http://localhost/?a=b&c=d"), "");
	
	_wi_test_settings_read(WI_STR("name==\n"));
	WI_TEST_ASSERT_EQUAL_INSTANCES(_wi_test_settings_name, WI_STR("="), "");
	
	_wi_test_settings_read(WI_STR("name =\n"));
	WI_TEST_ASSERT_EQUAL_INSTANCES(_wi_test_settings_name, WI_STR(""), "");
}



void wi_test_settings_unknown(void) {
	/* names that sort before, between and after the known ones */
	_wi_test_settings_read(WI_STR("= 1\na = 1\nnamf = 1\nzzz = 1\nname = b\n"));
	
	WI_TEST_ASSERT_EQUAL_INSTANCES(_wi_test_settings_name, WI_STR("b"), "");
	WI_TEST_ASSERT_EQUALS(_wi_test_settings_port, 0U, "");
}



/* Whoever checks the file would not see the setting that the server uses */
void wi_test_settings_zero_bytes(void) {
	static const char	*lines[] = { "users\0x = /b\n", "users = /b\0x\n", "\0users = /b\n" };
	static const size_t	lengths[] = { 13, 13, 12 };
	wi_settings_t		*settings;
	wi_uinteger_t		i;
	
	settings = wi_autorelease(wi_settings_init_with_spec(wi_settings_alloc(),
		_wi_test_settings_spec, WI_ARRAY_SIZE(_wi_test_settings_spec)));
	
	_wi_test_settings_read_with_settings(WI_STR("users = /a\n"), settings);
	
	wi_settings_config_path = wi_fs_temporary_path_with_template(WI_STR(WI_TEST_FOLDER "/libwired-tests.XXXXXXXX"));
	
	for(i = 0; i < WI_ARRAY_SIZE(lines); i++) {
		WI_TEST_ASSERT_TRUE(wi_string_write_to_file(wi_string_with_bytes(lines[i], lengths[i]), wi_settings_config_path), "%m");
		WI_TEST_ASSERT_FALSE(wi_settings_read_file(settings), "%lu", i);
		WI_TEST_ASSERT_EQUAL_INSTANCES(_wi_test_settings_users, WI_STR("/a"), "%lu", i);
	}
	
	WI_TEST_ASSERT_TRUE(wi_fs_delete_path(wi_settings_config_path), "%m");
	
	/* nobody reads a comment */
	_wi_test_settings_read_with_settings(wi_string_with_bytes("# \0\nusers = /b\n", 15), settings);
	
	WI_TEST_ASSERT_EQUAL_INSTANCES(_wi_test_settings_users, WI_STR("/b"), "");
}



void wi_test_settings_reload(void) {
	wi_settings_t	*settings;
	wi_string_t		*name, *users;
	
	settings = wi_autorelease(wi_settings_init_with_spec(wi_settings_alloc(),
		_wi_test_settings_spec, WI_ARRAY_SIZE(_wi_test_settings_spec)));
	
	_wi_test_settings_read_with_settings(WI_STR("name = a\nusers = b\n"), settings);
	
	name	= _wi_test_settings_name;
	users	= _wi_test_settings_users;
	
	WI_TEST_ASSERT_EQUAL_INSTANCES(users, WI_STR("b"), "");
	
	/* an equal value is kept, a replaced one stays valid */
	_wi_test_settings_read_with_settings(WI_STR("name = a\n"), settings);
	
	WI_TEST_ASSERT_TRUE(_wi_test_settings_name == name, "");
	WI_TEST_ASSERT_EQUAL_INSTANCES(_wi_test_settings_users, WI_STR("etc/users"), "");
	WI_TEST_ASSERT_EQUAL_INSTANCES(users, WI_STR("b"), "");
}



void wi_test_settings_invalid(void) {
	static const char	*lines[] = {
		"nonsense",
#ifndef _WIN32
		/* there, it is always the one that runs the program */
		"user = no-such-user", "user =", "group = no-such-group",
#endif
		"limit = ten", "limit = 10x", "limit = -1", "limit = 4294967296",
		"size = ten", "size = -1", "size = 9223372036854775808",
		"idle time = soon", "idle time = -1", "idle time = nan",
		"port = 0", "port = 65536", "port = no-such-service",
		"register = maybe",
		"regexp = a", "regexp = /(/", "regexp = /a/q"
	};
	wi_settings_t		*settings;
	wi_string_t			*log, *path;
	wi_uinteger_t		i;
	
	settings = wi_autorelease(wi_settings_init_with_spec(wi_settings_alloc(),
		_wi_test_settings_spec, WI_ARRAY_SIZE(_wi_test_settings_spec)));
	
	_wi_test_settings_read_with_settings(WI_STR("name = a\nlimit = 10\nregexp = /a/\nregister = yes\nidle time = 1.5\n"), settings);
	
	wi_settings_config_path = wi_fs_temporary_path_with_template(WI_STR(WI_TEST_FOLDER "/libwired-tests.XXXXXXXX"));
	
	for(i = 0; i < WI_ARRAY_SIZE(lines); i++) {
		wi_log_path = wi_fs_temporary_path_with_template(WI_STR(WI_TEST_FOLDER "/libwired-tests.XXXXXXXX"));
		wi_log_file = true;
		
		wi_string_write_to_file(wi_string_with_format(WI_STR("name = b\n%s\nlimit = 20\n"), lines[i]), wi_settings_config_path);
		
		WI_TEST_ASSERT_FALSE(wi_settings_read_file(settings), "%s", lines[i]);
		
		wi_log_file = false;
		log = wi_autorelease(wi_string_init_with_contents_of_file(wi_string_alloc(), wi_log_path));
		
		WI_TEST_ASSERT_TRUE(wi_string_contains_string(log, WI_STR(" line 2: "), 0), "%s", lines[i]);
		WI_TEST_ASSERT_TRUE(wi_fs_delete_path(wi_log_path), "%m");
		
		/* everything is as before */
		WI_TEST_ASSERT_EQUAL_INSTANCES(_wi_test_settings_name, WI_STR("a"), "%s", lines[i]);
		WI_TEST_ASSERT_EQUALS(_wi_test_settings_limit, 10U, "%s", lines[i]);
		WI_TEST_ASSERT_TRUE(_wi_test_settings_register, "%s", lines[i]);
		WI_TEST_ASSERT_EQUAL_INSTANCES(wi_regexp_string(_wi_test_settings_regexp), WI_STR("/a/"), "%s", lines[i]);
	}
	
	WI_TEST_ASSERT_TRUE(wi_fs_delete_path(wi_settings_config_path), "%m");
	
	/* from another file, and without one */
	path = wi_fs_temporary_path_with_template(WI_STR(WI_TEST_FOLDER "/libwired-tests.XXXXXXXX"));
	
	WI_TEST_ASSERT_TRUE(wi_string_write_to_file(WI_STR("name = c\nregister = yes\n"), path), "%m");
	WI_TEST_ASSERT_TRUE(wi_settings_read_file_at_path(settings, path), "");
	WI_TEST_ASSERT_EQUAL_INSTANCES(_wi_test_settings_name, WI_STR("c"), "");
	WI_TEST_ASSERT_TRUE(wi_fs_delete_path(path), "%m");
	
	wi_settings_read_defaults(settings);
	WI_TEST_ASSERT_FALSE(_wi_test_settings_register, "");
	
	_wi_test_settings_read_with_settings(WI_STR("name = a\n"), settings);
	
	/* a folder can be opened, but not read */
	wi_settings_config_path = WI_STR(WI_TEST_FOLDER);
	
	WI_TEST_ASSERT_FALSE(wi_settings_read_file(settings), "");
	WI_TEST_ASSERT_EQUAL_INSTANCES(_wi_test_settings_name, WI_STR("a"), "");
}



void wi_test_settings_sizes(void) {
	_wi_test_settings_read(WI_STR("size = 5000000000000\nlimit = 4294967295\n"));
	WI_TEST_ASSERT_TRUE(_wi_test_settings_size == 5000000000000ULL, "");
	WI_TEST_ASSERT_TRUE(_wi_test_settings_limit == 4294967295ULL, "");
	
	_wi_test_settings_read(WI_STR("size = 9223372036854775807\n"));
	WI_TEST_ASSERT_TRUE(_wi_test_settings_size == INT64_MAX, "");
}



void wi_test_settings_booleans(void) {
	_wi_test_settings_read(WI_STR("register = True\nname = a\n"));
	WI_TEST_ASSERT_TRUE(_wi_test_settings_register, "");
	
	_wi_test_settings_read(WI_STR("register = false\nname = a\n"));
	WI_TEST_ASSERT_FALSE(_wi_test_settings_register, "");
	
	_wi_test_settings_read(WI_STR("register = 1\nname = a\n"));
	WI_TEST_ASSERT_TRUE(_wi_test_settings_register, "");
}



void wi_test_settings_empty_values(void) {
	/* as if they were missing; lines can end like on Windows */
	_wi_test_settings_read(WI_STR("limit =\r\nidle time =\r\nregister =\r\nregexp =\r\n\r\n  \n  # comment\nname = a\r\n"));
	
	WI_TEST_ASSERT_EQUALS(_wi_test_settings_limit, 0U, "");
	WI_TEST_ASSERT_EQUALS(_wi_test_settings_idletime, 0.0, "");
	WI_TEST_ASSERT_FALSE(_wi_test_settings_register, "");
	WI_TEST_ASSERT_NULL(_wi_test_settings_regexp, "");
	WI_TEST_ASSERT_EQUAL_INSTANCES(_wi_test_settings_name, WI_STR("a"), "");
}



void wi_test_config_equal_signs(void) {
	wi_config_t		*config;
	wi_string_t		*path;
	
	path = wi_fs_temporary_path_with_template(WI_STR(WI_TEST_FOLDER "/libwired-tests.XXXXXXXX"));
	
	WI_TEST_ASSERT_TRUE(wi_string_write_to_file(WI_STR("name = a=b=c\n"), path), "%m");
	
	config = wi_autorelease(wi_config_init_with_path(wi_config_alloc(), path,
		wi_dictionary_with_data_and_keys(WI_INT32(WI_CONFIG_STRING), WI_STR("name"), NULL), NULL));
	
	WI_TEST_ASSERT_TRUE(wi_config_read_file(config), "%m");
	WI_TEST_ASSERT_EQUAL_INSTANCES(wi_config_string_for_name(config, WI_STR("name")), WI_STR("a=b=c"), "");
	WI_TEST_ASSERT_TRUE(wi_fs_delete_path(path), "%m");
}
