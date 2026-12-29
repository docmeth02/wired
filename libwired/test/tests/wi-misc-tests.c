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

#include <math.h>
#include <string.h>
#include <wired/wired.h>
#include <wired/wi-private.h>

WI_TEST_EXPORT void						wi_test_date_rfc3339(void);
WI_TEST_EXPORT void						wi_test_regexp_groups(void);
WI_TEST_EXPORT void						wi_test_error_string(void);
WI_TEST_EXPORT void						wi_test_random(void);
WI_TEST_EXPORT void						wi_test_log_limit(void);
WI_TEST_EXPORT void						wi_test_log_escape(void);
WI_TEST_EXPORT void						wi_test_log_long_lines(void);



void wi_test_date_rfc3339(void) {
	wi_string_t		*string;
	wi_date_t		*date;
	
	date = wi_date_with_rfc3339_string(WI_STR("2008-06-01T17:28:00Z"));
	WI_TEST_ASSERT_EQUAL_INSTANCES(wi_date_with_rfc3339_string(wi_date_rfc3339_string(date)), date, "");
	
	/* whatever the time zone of this computer is */
	WI_TEST_ASSERT_EQUALS(wi_date_time_interval(date), 1212341280.0, "");
	WI_TEST_ASSERT_EQUAL_INSTANCES(wi_date_with_rfc3339_string(WI_STR("2008-06-01T17:28:00+00:00")), date, "");
	WI_TEST_ASSERT_EQUAL_INSTANCES(wi_date_with_rfc3339_string(WI_STR("2008-06-01T22:58:00+05:30")), date, "");
	WI_TEST_ASSERT_EQUAL_INSTANCES(wi_date_with_rfc3339_string(WI_STR("2008-06-01T09:28:00-08:00")), date, "");
	
	/* the year has more or fewer than four digits */
	string = wi_date_rfc3339_string(wi_date_with_time_interval(-62000000000.0));
	WI_TEST_ASSERT_EQUALS(wi_string_character_at_index(string, wi_string_length(string) - 3), ':', "");
	string = wi_date_rfc3339_string(wi_date_with_time_interval(1e12));
	WI_TEST_ASSERT_EQUALS(wi_string_character_at_index(string, wi_string_length(string) - 3), ':', "");
	
	WI_TEST_ASSERT_NOT_NULL(wi_time_interval_string_with_format(INFINITY, WI_STR("%Y")), "");
	WI_TEST_ASSERT_NOT_NULL(wi_time_interval_string(-1e300), "");
	
	/* the result does not fit into the buffer */
	WI_TEST_ASSERT_EQUAL_INSTANCES(wi_date_string_with_format(date, WI_STR("")), WI_STR(""), "");
}



void wi_test_regexp_groups(void) {
	wi_regexp_t		*regexp;
	
	regexp = wi_regexp_with_string(WI_STR("/(a)|(b)/"));
	
	WI_TEST_ASSERT_NOT_NULL(regexp, "%m");
	WI_TEST_ASSERT_EQUAL_INSTANCES(wi_regexp_string_by_matching_string(regexp, WI_STR("b"), 2), WI_STR("b"), "");
	WI_TEST_ASSERT_NULL(wi_regexp_string_by_matching_string(regexp, WI_STR("b"), 1), "");
	WI_TEST_ASSERT_NULL(wi_regexp_string_by_matching_string(regexp, WI_STR("c"), 0), "");
}



void wi_test_error_string(void) {
	/* a domain whose strings have to be set together with the code */
	wi_error_set_error(WI_ERROR_DOMAIN_OPENSSL_SSL, 1000);
	WI_TEST_ASSERT_EQUAL_INSTANCES(wi_string_with_format(WI_STR("%m")), WI_STR("Unknown error"), "");
	
	wi_error_set_libwired_error_with_string(WI_ERROR_P7_INVALIDSPEC, WI_STR("foo"));
	wi_error_set_error_with_string(wi_error_domain(), wi_error_code(), wi_error_string());
	WI_TEST_ASSERT_EQUAL_INSTANCES(wi_error_string(), WI_STR("Invalid specification: foo"), "");
}



void wi_test_random(void) {
	unsigned char	zero[64], bytes1[64], bytes2[64];
	
	memset(zero, 0, sizeof(zero));
	memset(bytes1, 0, sizeof(bytes1));
	
	wi_random_get_bytes(bytes1, sizeof(bytes1));
	wi_random_get_bytes(bytes2, sizeof(bytes2));
	
	WI_TEST_ASSERT_TRUE(memcmp(bytes1, zero, sizeof(zero)) != 0, "");
	WI_TEST_ASSERT_TRUE(memcmp(bytes1, bytes2, sizeof(bytes1)) != 0, "");
}



void wi_test_log_limit(void) {
	wi_string_t		*string;
	wi_uinteger_t	i;
	
	wi_log_path		= wi_fs_temporary_path_with_template(WI_STR(WI_TEST_FOLDER "/libwired-tests.XXXXXXXX"));
	wi_log_file		= true;
	wi_log_limit	= 5;
	
	for(i = 0; i < 20; i++)
		wi_log_info(WI_STR("line %lu"), i);
	
	wi_log_file		= false;
	wi_log_limit	= 0;
	string			= wi_autorelease(wi_string_init_with_contents_of_file(wi_string_alloc(), wi_log_path));
	
	WI_TEST_ASSERT_TRUE(wi_fs_delete_path(wi_log_path), "%m");
	WI_TEST_ASSERT_FALSE(wi_string_contains_string(string, WI_STR("line 1\n"), 0), "%@", string);
	WI_TEST_ASSERT_TRUE(wi_string_contains_string(string, WI_STR("line 19\n"), 0), "%@", string);
}



void wi_test_log_escape(void) {
	static const struct {
		const char		*text;
		const char		*line;
	} texts[] = {
		{ "a\nb\r\tc\33[2J\177",					"a\\x0ab\\x0d\\x09c\\x1b[2J\\x7f" },
		/* C1 control characters in UTF-8, and alone */
		{ "\302\233" "2J \302\205 \233" "2J",		"\\xc2\\x9b2J \\xc2\\x85 \\x9b2J" },
		/* valid UTF-8 with 2 to 4 bytes, and the first character after C1 */
		{ "\303\244 \342\202\254 \360\237\230\200 \302\240", "\303\244 \342\202\254 \360\237\230\200 \302\240" },
		/* overlong, a surrogate, too large, and cut off */
		{ "\300\212 \340\200\212",					"\\xc0\\x8a \\xe0\\x80\\x8a" },
		{ "\355\240\200 \364\220\200\200",			"\\xed\\xa0\\x80 \\xf4\\x90\\x80\\x80" },
		{ "\342\202",								"\\xe2\\x82" }
	};
	wi_string_t			*string;
	wi_uinteger_t		i;
	
	wi_log_path	= wi_fs_temporary_path_with_template(WI_STR(WI_TEST_FOLDER "/libwired-tests.XXXXXXXX"));
	wi_log_file	= true;
	
	for(i = 0; i < WI_ARRAY_SIZE(texts); i++)
		wi_log_info(WI_STR("%s"), texts[i].text);
	
	wi_log_info(WI_STR("%@"), wi_string_with_bytes("a\0b", 3));
	
	wi_log_file	= false;
	string		= wi_autorelease(wi_string_init_with_contents_of_file(wi_string_alloc(), wi_log_path));
	
	WI_TEST_ASSERT_TRUE(wi_fs_delete_path(wi_log_path), "%m");
	WI_TEST_ASSERT_EQUALS(wi_array_count(wi_string_components_separated_by_string(string, WI_STR("\n"))), WI_ARRAY_SIZE(texts) + 2, "");
	
	for(i = 0; i < WI_ARRAY_SIZE(texts); i++)
		WI_TEST_ASSERT_TRUE(wi_string_contains_string(string, wi_string_with_format(WI_STR("Info: %s\n"), texts[i].line), 0), "%lu", i);
	
	WI_TEST_ASSERT_TRUE(wi_string_contains_string(string, WI_STR("Info: a\\x00b\n"), 0), "");
}



/* the start and the end of a long line stay, and no character is torn apart */
void wi_test_log_long_lines(void) {
	static const char	*fillers[] = { "x", "\303\244", "\342\202\254", "\360\237\230\200", "\033", "\\", "\\\303\244", "\\\033" };
	wi_mutable_string_t	*text;
	wi_string_t			*string, *line;
	wi_array_t			*lines;
	wi_uinteger_t		i, j, k;
	
	wi_log_path	= wi_fs_temporary_path_with_template(WI_STR(WI_TEST_FOLDER "/libwired-tests.XXXXXXXX"));
	wi_log_file	= true;
	
	for(i = 0; i < WI_ARRAY_SIZE(fillers); i++) {
		/* so that both ends of what is left out are at each place of a character */
		for(j = 0; j < 8; j++) {
			text = wi_mutable_string();
			
			for(k = 0; k < j; k++)
				wi_mutable_string_append_cstring(text, "-");
			
			for(k = 0; k < 10000; k++)
				wi_mutable_string_append_cstring(text, fillers[i]);
			
			for(k = 0; k < j; k++)
				wi_mutable_string_append_cstring(text, "-");
			
			wi_log_info(WI_STR("start %@ end"), text);
		}
	}
	
	/* one that just fits */
	text = wi_mutable_string();
	
	for(k = 0; k < 4096; k++)
		wi_mutable_string_append_cstring(text, "y");
	
	wi_log_info(WI_STR("%@"), text);
	
	wi_log_file	= false;
	string		= wi_autorelease(wi_string_init_with_contents_of_file(wi_string_alloc(), wi_log_path));
	lines		= wi_string_components_separated_by_string(string, WI_STR("\n"));
	
	WI_TEST_ASSERT_TRUE(wi_fs_delete_path(wi_log_path), "%m");
	WI_TEST_ASSERT_EQUALS(wi_array_count(lines), 8 * WI_ARRAY_SIZE(fillers) + 2, "");
	WI_TEST_ASSERT_TRUE(wi_string_is_utf8(string), "");
	
	for(i = 0; i < 8 * WI_ARRAY_SIZE(fillers); i++) {
		line = WI_ARRAY(lines, i);
		
		WI_TEST_ASSERT_TRUE(wi_string_length(line) > 4000 && wi_string_length(line) < 4300, "%lu: %lu", i, wi_string_length(line));
		WI_TEST_ASSERT_TRUE(wi_string_contains_string(line, WI_STR("Info: start "), 0), "%@", line);
		WI_TEST_ASSERT_TRUE(wi_string_contains_string(line, WI_STR(" bytes left out ...] "), 0), "%@", line);
		WI_TEST_ASSERT_TRUE(wi_string_has_suffix(line, WI_STR(" end")), "%@", line);
		
		if(strcmp(fillers[i / 8], "\033") == 0) {
			WI_TEST_ASSERT_TRUE(wi_string_contains_string(line, WI_STR("\\x1b [... "), 0), "%@", line);
			WI_TEST_ASSERT_TRUE(wi_string_contains_string(line, WI_STR(" ...] \\x1b"), 0), "%@", line);
		}
		
		/* a backslash of the text itself directly before each of them */
		if(strcmp(fillers[i / 8], "\\\033") == 0) {
			WI_TEST_ASSERT_TRUE(wi_string_contains_string(line, WI_STR("\\x1b [... "), 0) ||
								wi_string_contains_string(line, WI_STR("\\x1b\\ [... "), 0), "%@", line);
			WI_TEST_ASSERT_TRUE(wi_string_contains_string(line, WI_STR(" ...] \\x1b\\"), 0) ||
								wi_string_contains_string(line, WI_STR(" ...] \\\\x1b"), 0), "%@", line);
		}
	}
	
	WI_TEST_ASSERT_TRUE(wi_string_has_suffix(WI_ARRAY(lines, i), text), "%@", WI_ARRAY(lines, i));
}
