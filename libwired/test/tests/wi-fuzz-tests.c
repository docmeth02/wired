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

#include <stdlib.h>
#include <string.h>
#include <wired/wired.h>

#include "test.h"

/* Each test mutates valid input for a short time. The sequence is always the same, so a failure can
   be repeated. Set WI_FUZZ_TIME to a number of seconds to run longer, and WI_FUZZ_SEED to a number
   for another sequence. */

WI_TEST_EXPORT void						wi_test_fuzz_commands(void);
WI_TEST_EXPORT void						wi_test_fuzz_paths(void);
WI_TEST_EXPORT void						wi_test_fuzz_strings(void);
WI_TEST_EXPORT void						wi_test_fuzz_utf8(void);
WI_TEST_EXPORT void						wi_test_fuzz_values(void);
WI_TEST_EXPORT void						wi_test_fuzz_urls(void);
WI_TEST_EXPORT void						wi_test_fuzz_settings(void);
WI_TEST_EXPORT void						wi_test_fuzz_plists(void);
WI_TEST_EXPORT void						wi_test_fuzz_p7_specs(void);
WI_TEST_EXPORT void						wi_test_fuzz_p7_messages(void);


#define _WI_TEST_FUZZ_TIME				0.3
#define _WI_TEST_FUZZ_MAX_MUTATIONS		8
#define _WI_TEST_FUZZ_MAX_LENGTH		20000

typedef void							_wi_test_fuzz_func_t(wi_string_t *);


static void								_wi_test_fuzz(_wi_test_fuzz_func_t *, wi_array_t *);
static uint32_t							_wi_test_fuzz_random(uint32_t);
static void								_wi_test_fuzz_mutate(wi_mutable_string_t *);

static void								_wi_test_fuzz_command(wi_string_t *);
static void								_wi_test_fuzz_path(wi_string_t *);
static void								_wi_test_fuzz_string(wi_string_t *);
static void								_wi_test_fuzz_utf8(wi_string_t *);
static void								_wi_test_fuzz_value(wi_string_t *);
static void								_wi_test_fuzz_url(wi_string_t *);
static void								_wi_test_fuzz_setting(wi_string_t *);

#ifdef WI_PLIST
static void								_wi_test_fuzz_plist(wi_string_t *);
#endif

#ifdef WI_P7
static void								_wi_test_fuzz_p7_spec(wi_string_t *);
static void								_wi_test_fuzz_p7_message(wi_string_t *);

static wi_p7_spec_t						*_wi_test_fuzz_spec;
#endif

static uint64_t							_wi_test_fuzz_state;

static wi_string_t						*_wi_test_fuzz_name;
static wi_uinteger_t					_wi_test_fuzz_port;
static wi_boolean_t						_wi_test_fuzz_bool;
static wi_time_interval_t				_wi_test_fuzz_interval;

static wi_settings_spec_t				_wi_test_fuzz_settings_spec[] = {
	{ "bool",		WI_SETTINGS_BOOL,			&_wi_test_fuzz_bool },
	{ "interval",	WI_SETTINGS_TIME_INTERVAL,	&_wi_test_fuzz_interval },
	{ "name",		WI_SETTINGS_STRING,			&_wi_test_fuzz_name },
	{ "port",		WI_SETTINGS_PORT,			&_wi_test_fuzz_port }
};

static const char						*_wi_test_fuzz_tokens[] = {
	"\4", "\34", "\35", "\36", " ", "/", "//", "..", "/../", "~", "~root", "%@", "%s", "%n", "=", ":", "://", "@",
	"\n", "\r\n", "*", "255", "-1", "0", "2147483648", "18446744073709551616", "1e999", "\303\244", "\377", "<", "/>",
	"<key>", "&amp;", "\"", "\177\377\377\377"
};



static void _wi_test_fuzz(_wi_test_fuzz_func_t *function, wi_array_t *samples) {
	wi_pool_t				*pool;
	wi_mutable_string_t		*string;
	wi_time_interval_t		stop;
	wi_log_level_t			level;
	const char				*time, *seed;
	wi_uinteger_t			i, count = 0;
	
	time					= getenv("WI_FUZZ_TIME");
	seed					= getenv("WI_FUZZ_SEED");
	stop					= wi_time_interval() + (time ? atof(time) : _WI_TEST_FUZZ_TIME);
	_wi_test_fuzz_state		= 88172645463325252ULL ^ (seed ? strtoull(seed, NULL, 10) : 0);
	level					= wi_log_level;
	
	do {
		pool = wi_pool_init(wi_pool_alloc());
		
		string = wi_autorelease(wi_mutable_copy(WI_ARRAY(samples, count % wi_array_count(samples))));
		
		for(i = _wi_test_fuzz_random(_WI_TEST_FUZZ_MAX_MUTATIONS); i > 0; i--)
			_wi_test_fuzz_mutate(string);
		
		wi_log_level = WI_LOG_FATAL;
		(*function)(string);
		wi_log_level = level;
		
		count++;
		
		wi_release(pool);
	} while(wi_time_interval() < stop);
	
	wi_log_info(WI_STR("%lu inputs"), count);
}



static uint32_t _wi_test_fuzz_random(uint32_t limit) {
	_wi_test_fuzz_state ^= _wi_test_fuzz_state << 13;
	_wi_test_fuzz_state ^= _wi_test_fuzz_state >> 7;
	_wi_test_fuzz_state ^= _wi_test_fuzz_state << 17;
	
	return (limit > 0) ? (_wi_test_fuzz_state >> 32) % limit : 0;
}



static void _wi_test_fuzz_mutate(wi_mutable_string_t *string) {
	wi_string_t		*substring;
	wi_uinteger_t	index, length;
	char			ch;
	
	index	= _wi_test_fuzz_random(wi_string_length(string) + 1);
	length	= _wi_test_fuzz_random(wi_string_length(string) - index + 1);
	ch		= _wi_test_fuzz_random(256);
	
	switch(_wi_test_fuzz_random(6)) {
		case 0:
			wi_mutable_string_insert_string_at_index(string, wi_string_with_bytes(&ch, 1), index);
			break;
		
		case 1:
			if(index < wi_string_length(string))
				wi_mutable_string_replace_characters_in_range_with_string(string, wi_make_range(index, 1), wi_string_with_bytes(&ch, 1));
			break;
		
		case 2:
			wi_mutable_string_delete_characters_in_range(string, wi_make_range(index, length));
			break;
		
		case 3:
			substring = wi_string_substring_with_range(string, wi_make_range(index, length));
			
			if(wi_string_length(string) + length < _WI_TEST_FUZZ_MAX_LENGTH)
				wi_mutable_string_insert_string_at_index(string, substring, _wi_test_fuzz_random(wi_string_length(string) + 1));
			break;
		
		default:
			wi_mutable_string_insert_cstring_at_index(string, _wi_test_fuzz_tokens[_wi_test_fuzz_random(WI_ARRAY_SIZE(_wi_test_fuzz_tokens))], index);
			break;
	}
}



#pragma mark -

void wi_test_fuzz_commands(void) {
	_wi_test_fuzz(_wi_test_fuzz_command, wi_array_with_data(
		WI_STR("HELLO\4"),
		WI_STR("SAY 1\34hello world\4"),
		WI_STR("GET /folder/file\0340\4"),
		WI_STR("300 1\34hello\34world\35a\36b\4"),
		WI_STR("/msg nick hello world"),
		NULL));
}



static void _wi_test_fuzz_command(wi_string_t *string) {
	wi_string_t		*command, *arguments_string;
	wi_array_t		*arguments;
	uint32_t		message;
	
	wi_parse_wired_command(string, &command, &arguments);
	WI_TEST_ASSERT_NOT_NULL(command, "");
	WI_TEST_ASSERT_NOT_NULL(arguments, "");
	WI_TEST_ASSERT_TRUE(wi_string_has_prefix(string, command), "");
	WI_TEST_ASSERT_TRUE(wi_string_contains_string(string, wi_array_components_joined_by_string(arguments, WI_STR("\34")), 0) ||
						wi_string_length(wi_array_components_joined_by_string(arguments, WI_STR("\34"))) == 0, "");
	
	wi_parse_wired_message(string, &message, &arguments);
	WI_TEST_ASSERT_NOT_NULL(arguments, "");
	
	wi_parse_wire_command(string, &command, &arguments_string);
	WI_TEST_ASSERT_NOT_NULL(command, "");
	WI_TEST_ASSERT_NOT_NULL(arguments_string, "");
	
	(void) wi_array_init_with_argument_string(wi_autorelease(wi_array_alloc()), arguments_string, _wi_test_fuzz_random(4) - 1);
}



void wi_test_fuzz_paths(void) {
	_wi_test_fuzz(_wi_test_fuzz_path, wi_array_with_data(
		WI_STR("/"),
		WI_STR("/usr/./local/../wired.conf"),
		WI_STR("~/a/b"),
		WI_STR("a/../../b.txt"),
		WI_STR("/a//b//"),
		NULL));
}



static void _wi_test_fuzz_path(wi_string_t *string) {
	wi_string_t		*path;
	
	path = wi_string_by_normalizing_path(string);
	
	WI_TEST_ASSERT_EQUAL_INSTANCES(wi_string_by_normalizing_path(path), path, "");
	WI_TEST_ASSERT_EQUALS(wi_string_has_prefix(path, WI_STR("/")), wi_string_has_prefix(string, WI_STR("/")), "");
	WI_TEST_ASSERT_FALSE(wi_string_contains_string(path, WI_STR("//"), 0), "");
	
	if(wi_string_has_prefix(path, WI_STR("/"))) {
		WI_TEST_ASSERT_FALSE(wi_array_contains_data(wi_string_path_components(path), WI_STR("..")), "");
	}
	
	WI_TEST_ASSERT_NOT_NULL(wi_string_last_path_component(string), "");
	WI_TEST_ASSERT_NOT_NULL(wi_string_by_deleting_last_path_component(string), "");
	WI_TEST_ASSERT_NOT_NULL(wi_string_path_extension(string), "");
	WI_TEST_ASSERT_NOT_NULL(wi_string_by_deleting_path_extension(string), "");
	WI_TEST_ASSERT_NOT_NULL(wi_string_by_appending_path_component(path, string), "");
	
	if(_wi_test_fuzz_random(100) == 0) {
		WI_TEST_ASSERT_NOT_NULL(wi_string_by_expanding_tilde_in_path(string), "");
	}
}



void wi_test_fuzz_strings(void) {
	_wi_test_fuzz(_wi_test_fuzz_string, wi_array_with_data(
		WI_STR(""),
		WI_STR("hello world"),
		wi_string_with_format(WI_STR("%250d"), 1),
		wi_string_with_format(WI_STR("%500d"), 1),
		NULL));
}



static void _wi_test_fuzz_string(wi_string_t *string) {
	wi_string_t		*other;
	wi_range_t		range;
	wi_uinteger_t	length, index;
	int				width;
	
	length			= wi_string_length(string);
	range.location	= _wi_test_fuzz_random(length + 1);
	range.length	= _wi_test_fuzz_random(length - range.location + 1);
	other			= wi_string_substring_with_range(string, range);
	width			= (int) _wi_test_fuzz_random(600) - 300;
	
	WI_TEST_ASSERT_EQUALS(wi_string_length(wi_string_with_format(WI_STR("%@ %@"), string, other)), length + range.length + 1, "");
	WI_TEST_ASSERT_TRUE(wi_string_length(wi_string_with_format(WI_STR("%*d"), width, 1)) >= (wi_uinteger_t) abs(width), "");
	WI_TEST_ASSERT_TRUE(wi_string_length(wi_string_with_format(WI_STR("%.*s"), abs(width), wi_string_cstring(string))) <= (wi_uinteger_t) abs(width), "");
	
	WI_TEST_ASSERT_EQUAL_INSTANCES(wi_string_by_inserting_string_at_index(
		wi_string_by_deleting_characters_in_range(string, range), other, range.location), string, "");
	WI_TEST_ASSERT_EQUAL_INSTANCES(wi_string_by_replacing_characters_in_range_with_string(string, range, other), string, "");
	
	if(range.length > 0) {
		index = wi_string_index_of_string(string, other, 0);
		WI_TEST_ASSERT_TRUE(index <= range.location, "");
		index = wi_string_index_of_string(string, other, WI_STRING_BACKWARDS);
		WI_TEST_ASSERT_TRUE(index != WI_NOT_FOUND && index >= range.location, "");
		
		WI_TEST_ASSERT_EQUAL_INSTANCES(wi_string_by_replacing_string_with_string(string, other, other, 0), string, "");
	}
	
	WI_TEST_ASSERT_EQUAL_INSTANCES(wi_array_components_joined_by_string(
		wi_string_components_separated_by_string(string, WI_STR("/")), WI_STR("/")), string, "");
	WI_TEST_ASSERT_TRUE(wi_string_length(wi_string_by_deleting_surrounding_whitespace(string)) <= length, "");
	
#ifdef WI_ICONV
	WI_TEST_ASSERT_NOT_NULL(wi_string_by_converting_encoding(string,
		wi_string_encoding_with_charset(WI_STR("UTF-8"), 0),
		wi_string_encoding_with_charset(WI_STR("ISO-8859-1"), WI_STRING_ENCODING_TRANSLITERATE)), "");
#endif
}



void wi_test_fuzz_utf8(void) {
	_wi_test_fuzz(_wi_test_fuzz_utf8, wi_array_with_data(
		WI_STR("hello world"),
		WI_STR("Gr\303\274\303\237e \344\275\240\345\245\275 \360\237\230\200"),
		WI_STR("\342\202\254\342\202\254\342\202\254\342\202\254\342\202\254\342\202\254"),
		WI_STR("\355\237\277\356\200\200\360\220\200\200\364\217\277\277"),
		NULL));
}



static void _wi_test_fuzz_utf8(wi_string_t *string) {
	wi_string_t		*replaced;
	wi_uinteger_t	length;
	
	replaced	= wi_string_by_replacing_invalid_utf8(string);
	length		= wi_string_length(string);
	
	WI_TEST_ASSERT_TRUE(wi_string_is_utf8(replaced), "");
	WI_TEST_ASSERT_EQUALS(wi_is_equal(replaced, string), wi_string_is_utf8(string), "");
	
	/* one byte becomes three */
	WI_TEST_ASSERT_TRUE(wi_string_length(replaced) >= length && wi_string_length(replaced) <= 3 * length, "");
	WI_TEST_ASSERT_EQUALS((wi_string_length(replaced) - length) % 2, 0U, "");
}



void wi_test_fuzz_values(void) {
	_wi_test_fuzz(_wi_test_fuzz_value, wi_array_with_data(
		WI_STR("aGVsbG8gd29ybGQ="),
		WI_STR("2008-06-01T17:28:00Z"),
		WI_STR("2008-06-01T17:28:00+02:00"),
		WI_STR("127.0.0.0/8"),
		WI_STR("127.0.*.*"),
		WI_STR("127.0.0.0/255.0.0.0"),
		WI_STR("fe80::1"),
		WI_STR("8b7c2b9e-4b5a-4a4c-8a4c-1f2b3c4d5e6f"),
		WI_STR("1.5e10"),
		NULL));
}



static void _wi_test_fuzz_value(wi_string_t *string) {
	wi_date_t		*date;
	
	(void) wi_data_with_base64(string);
	(void) wi_uuid_with_string(string);
	(void) wi_ip_version(string);
	(void) wi_ip_matches_string(WI_STR("127.0.0.1"), string);
	(void) wi_ip_matches_string(WI_STR("::1"), string);
	(void) wi_string_integer(string);
	(void) wi_string_uinteger(string);
	(void) wi_string_double(string);
	(void) wi_hash(wi_number_with_double(wi_string_double(string)));
	
	date = wi_date_with_rfc3339_string(string);
	
	if(date) {
		WI_TEST_ASSERT_NOT_NULL(wi_date_rfc3339_string(date), "");
	}
}



void wi_test_fuzz_urls(void) {
	_wi_test_fuzz(_wi_test_fuzz_url, wi_array_with_data(
		WI_STR("wired://user:pass@localhost:2000/file.txt"),
		WI_STR("wiredtracker://localhost/"),
		WI_STR("http://[::1]:80/a?b=c"),
		NULL));
}



static void _wi_test_fuzz_url(wi_string_t *string) {
	wi_url_t		*url;
	
	url = wi_autorelease(wi_url_init_with_string(wi_url_alloc(), string));
	
	if(url) {
		(void) wi_url_is_valid(url);
		(void) wi_url_port(url);
		(void) wi_hash(url);
		
		WI_TEST_ASSERT_NOT_NULL(wi_url_string(url), "");
		WI_TEST_ASSERT_TRUE(wi_is_equal(wi_autorelease(wi_copy(url)), url), "");
	}
}



void wi_test_fuzz_settings(void) {
	wi_settings_config_path = wi_fs_temporary_path_with_template(WI_STR(WI_TEST_FOLDER "/libwired-tests.XXXXXXXX"));
	
	_wi_test_fuzz(_wi_test_fuzz_setting, wi_array_with_data(
		WI_STR("# comment\nname = a = b\nport = 2000\n"),
		WI_STR("bool = yes\ninterval = 1.5\nport = http\n"),
		NULL));
	
	WI_TEST_ASSERT_TRUE(wi_fs_delete_path(wi_settings_config_path), "%m");
}



static void _wi_test_fuzz_setting(wi_string_t *string) {
	wi_settings_t	*settings;
	
	settings = wi_autorelease(wi_settings_init_with_spec(wi_settings_alloc(),
		_wi_test_fuzz_settings_spec, WI_ARRAY_SIZE(_wi_test_fuzz_settings_spec)));
	
	WI_TEST_ASSERT_TRUE(wi_string_write_to_file(string, wi_settings_config_path), "%m");
	wi_settings_read_file(settings);
	WI_TEST_ASSERT_TRUE(_wi_test_fuzz_port <= 65535, "");
}



#pragma mark -

void wi_test_fuzz_plists(void) {
#ifdef WI_PLIST
	_wi_test_fuzz(_wi_test_fuzz_plist, wi_array_with_data(
		wi_autorelease(wi_string_init_with_contents_of_file(wi_string_alloc(),
			wi_string_by_appending_path_component(wi_test_fixture_path, WI_STR("wi-plist-tests-1.plist")))),
		WI_STR("<plist version=\"1.0\"><dict><key>a</key><array><date/><data/></array></dict></plist>"),
		NULL));
#endif
}



#ifdef WI_PLIST

static void _wi_test_fuzz_plist(wi_string_t *string) {
	wi_runtime_instance_t	*instance;
	
	instance = wi_plist_instance_for_string(string);
	
	if(instance) {
		(void) wi_plist_string_for_instance(instance);
	} else {
		WI_TEST_ASSERT_NOT_NULL(wi_error_string(), "");
	}
}

#endif



void wi_test_fuzz_p7_specs(void) {
#ifdef WI_P7
	_wi_test_fuzz(_wi_test_fuzz_p7_spec, wi_array_with_data(
		wi_autorelease(wi_string_init_with_contents_of_file(wi_string_alloc(),
			wi_string_by_appending_path_component(wi_test_fixture_path, WI_STR("wi-p7-spec-tests-1.xml")))),
		wi_autorelease(wi_string_init_with_contents_of_file(wi_string_alloc(),
			wi_string_by_appending_path_component(wi_test_fixture_path, WI_STR("wi-p7-spec-tests-2.xml")))),
		NULL));
#endif
}



void wi_test_fuzz_p7_messages(void) {
#ifdef WI_P7
	wi_p7_message_t		*message;
	wi_data_t			*data;
	
	_wi_test_fuzz_spec = wi_autorelease(wi_p7_spec_init_with_string(wi_p7_spec_alloc(),
		wi_autorelease(wi_string_init_with_contents_of_file(wi_string_alloc(),
			wi_string_by_appending_path_component(wi_test_fixture_path, WI_STR("wi-p7-spec-tests-2.xml")))), WI_P7_BOTH));
	
	WI_TEST_ASSERT_NOT_NULL(_wi_test_fuzz_spec, "%m");
	
	message = wi_p7_message_with_name(WI_STR("test.request"), _wi_test_fuzz_spec);
	
	WI_TEST_ASSERT_NOT_NULL(message, "%m");
	
	wi_p7_message_set_string_for_name(message, WI_STR("hello"), WI_STR("test.string"));
	wi_p7_message_set_bool_for_name(message, true, WI_STR("test.bool"));
	wi_p7_message_set_enum_for_name(message, 1, WI_STR("test.enum"));
	wi_p7_message_set_list_for_name(message, wi_array_with_data(WI_STR("a"), WI_STR("b"), NULL), WI_STR("test.list"));
	wi_p7_message_set_data_for_name(message, wi_data_with_bytes("data", 4), WI_STR("test.data"));
	wi_p7_message_set_date_for_name(message, wi_date(), WI_STR("test.date"));
	
	WI_TEST_ASSERT_TRUE(wi_p7_spec_verify_message(_wi_test_fuzz_spec, message), "%m");
	
	data = wi_p7_message_data_with_serialization(message, WI_P7_BINARY);
	
	_wi_test_fuzz(_wi_test_fuzz_p7_message, wi_array_with_data(wi_string_with_data(data), NULL));
#endif
}



#ifdef WI_P7

static void _wi_test_fuzz_p7_spec(wi_string_t *string) {
	wi_p7_spec_t	*p7_spec;
	
	p7_spec = wi_autorelease(wi_p7_spec_init_with_string(wi_p7_spec_alloc(), string, WI_P7_BOTH));
	
	if(p7_spec) {
		WI_TEST_ASSERT_NOT_NULL(wi_description(p7_spec), "");
	} else {
		WI_TEST_ASSERT_NOT_NULL(wi_error_string(), "");
	}
}



static void _wi_test_fuzz_p7_message(wi_string_t *string) {
	wi_p7_message_t		*message;
	void				*bytes;
	
	/* a buffer of the exact size, so that reading past the end is detected */
	bytes = wi_malloc(wi_string_length(string) + 1);
	memcpy(bytes, wi_string_cstring(string), wi_string_length(string));
	message = wi_p7_message_with_bytes(bytes, wi_string_length(string), WI_P7_BINARY, _wi_test_fuzz_spec);
	wi_free(bytes);
	
	if(message) {
		(void) wi_p7_spec_verify_message(_wi_test_fuzz_spec, message);
		
		WI_TEST_ASSERT_NOT_NULL(wi_description(message), "");
		WI_TEST_ASSERT_NOT_NULL(wi_p7_message_data_with_serialization(message, WI_P7_XML), "");
	}
}

#endif
