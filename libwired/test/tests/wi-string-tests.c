/* $Id$ */

/*
 *  Copyright (c) 2007-2009 Axel Andersson
 *  Copyright (c) 2026 docmeth02 et al.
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

#include <string.h>
#include <wired/wired.h>

WI_TEST_EXPORT void						wi_test_string_case(void);
WI_TEST_EXPORT void						wi_test_string_constant(void);
WI_TEST_EXPORT void						wi_test_string_compare(void);
WI_TEST_EXPORT void						wi_test_string_digest(void);
WI_TEST_EXPORT void						wi_test_string_length(void);
WI_TEST_EXPORT void						wi_test_string_format(void);
WI_TEST_EXPORT void						wi_test_string_numeric_conversions(void);
WI_TEST_EXPORT void						wi_test_string_paths(void);
WI_TEST_EXPORT void						wi_test_string_null(void);
WI_TEST_EXPORT void						wi_test_string_capacity(void);
WI_TEST_EXPORT void						wi_test_string_no_copy(void);
WI_TEST_EXPORT void						wi_test_string_insert(void);
WI_TEST_EXPORT void						wi_test_string_replace(void);
WI_TEST_EXPORT void						wi_test_string_whitespace(void);
WI_TEST_EXPORT void						wi_test_string_embedded_nul(void);
WI_TEST_EXPORT void						wi_test_string_backwards(void);
WI_TEST_EXPORT void						wi_test_string_format_long(void);
WI_TEST_EXPORT void						wi_test_string_format_width(void);
WI_TEST_EXPORT void						wi_test_string_normalize_path(void);
WI_TEST_EXPORT void						wi_test_string_expand_tilde(void);
WI_TEST_EXPORT void						wi_test_string_last_path_component(void);
WI_TEST_EXPORT void						wi_test_string_utf8(void);
WI_TEST_EXPORT void						wi_test_string_utf8_all_characters(void);
WI_TEST_EXPORT void						wi_test_string_write_to_file(void);


#define REPLACED						"\357\277\275"



void wi_test_string_case(void) {
	WI_TEST_ASSERT_EQUAL_INSTANCES(wi_string_lowercase_string(WI_STR("ABC")), WI_STR("abc"), "");
	WI_TEST_ASSERT_EQUAL_INSTANCES(wi_string_uppercase_string(WI_STR("abc")), WI_STR("ABC"), "");
}



void wi_test_string_constant(void) {
	WI_TEST_ASSERT_EQUALS(WI_STR("hello world"), WI_STR("hello world"), "");
	WI_TEST_ASSERT_TRUE(WI_STR("hello world") != WI_STR("hello another world"), "");
}



void wi_test_string_compare(void) {
	WI_TEST_ASSERT_TRUE(wi_is_equal(wi_string_with_cstring("hello world"), wi_string_with_cstring("hello world")), "");
	WI_TEST_ASSERT_FALSE(wi_is_equal(wi_string_with_cstring("hello world"), wi_string_with_cstring("hello another world")), "");
	WI_TEST_ASSERT_TRUE(wi_string_compare(wi_string_with_cstring("hello world"), wi_string_with_cstring("hello world")) == 0, "");
	WI_TEST_ASSERT_FALSE(wi_string_compare(wi_string_with_cstring("hello world"), wi_string_with_cstring("Hello world")) == 0, "");
	WI_TEST_ASSERT_FALSE(wi_string_compare(wi_string_with_cstring("hello world"), wi_string_with_cstring("hello another world")) == 0, "");
	WI_TEST_ASSERT_TRUE(wi_string_case_insensitive_compare(wi_string_with_cstring("hello world"), wi_string_with_cstring("Hello world")) == 0, "");
	WI_TEST_ASSERT_FALSE(wi_string_case_insensitive_compare(wi_string_with_cstring("hello world"), wi_string_with_cstring("Hello another world")) == 0, "");
}



void wi_test_string_digest(void) {
#ifdef WI_DIGESTS
	WI_TEST_ASSERT_EQUAL_INSTANCES(wi_string_md5(WI_STR("hello world")), WI_STR("5eb63bbbe01eeed093cb22bb8f5acdc3"), "");
	WI_TEST_ASSERT_EQUAL_INSTANCES(wi_string_sha1(WI_STR("hello world")), WI_STR("2aae6c35c94fcfb415dbe95f408b9ce91ee846ed"), "");
#endif
	
	WI_TEST_ASSERT_EQUAL_INSTANCES(wi_string_base64(WI_STR("hello world")), WI_STR("aGVsbG8gd29ybGQ="), "");
	WI_TEST_ASSERT_EQUAL_INSTANCES(wi_string_with_base64(WI_STR("aGVsbG8gd29ybGQ=")), WI_STR("hello world"), "");
}



void wi_test_string_format(void) {
	WI_TEST_ASSERT_EQUAL_INSTANCES(
		wi_string_with_format(WI_STR("'%d' '%u' '%p' '%.5f' '%@' '%@' '%#@' '%s' '%s' '%#s'"),
			-5, 5, (void *) 0xAC1DFEED, 3.1415926, WI_STR("hello world"), NULL, NULL, "hello world", NULL, NULL),
		WI_STR("'-5' '5' '0xac1dfeed' '3.14159' 'hello world' '(null)' '' 'hello world' '(null)' ''"),
		"");
}



void wi_test_string_length(void) {
	WI_TEST_ASSERT_EQUALS(wi_string_length(WI_STR("")), 0U, "");
	WI_TEST_ASSERT_EQUALS(wi_string_length(WI_STR("hello world")), 11U, "");
}



void wi_test_string_numeric_conversions(void) {
	WI_TEST_ASSERT_EQUALS(wi_string_bool(WI_STR("yes")), true, "");
	WI_TEST_ASSERT_EQUALS(wi_string_bool(WI_STR("no")), false, "");
	WI_TEST_ASSERT_EQUALS(wi_string_int32(WI_STR("2147483647")), 2147483647, "");
 	WI_TEST_ASSERT_EQUALS(wi_string_int32(WI_STR("2147483648")), 0, "");
	WI_TEST_ASSERT_EQUALS(wi_string_uint32(WI_STR("4294967295")), 4294967295U, "");
	WI_TEST_ASSERT_EQUALS(wi_string_uint32(WI_STR("4294967296")), 0U, "");
	WI_TEST_ASSERT_EQUALS(wi_string_uint32(WI_STR("-1")), 0U, "");
	WI_TEST_ASSERT_EQUALS(wi_string_int64(WI_STR("9223372036854775807")), 9223372036854775807LL, "");
	WI_TEST_ASSERT_EQUALS(wi_string_int64(WI_STR("9223372036854775808")), 0LL, "");
	WI_TEST_ASSERT_EQUALS(wi_string_uint64(WI_STR("18446744073709551615")), 18446744073709551615ULL, "");
	WI_TEST_ASSERT_EQUALS(wi_string_uint64(WI_STR("18446744073709551616")), 0ULL, "");

#ifdef WI_32
	WI_TEST_ASSERT_EQUALS(wi_string_integer(WI_STR("2147483647")), 2147483647, "");
	WI_TEST_ASSERT_EQUALS(wi_string_integer(WI_STR("2147483648")), 0, "");
	WI_TEST_ASSERT_EQUALS(wi_string_uinteger(WI_STR("4294967295")), 4294967295U, "");
	WI_TEST_ASSERT_EQUALS(wi_string_uinteger(WI_STR("4294967296")), 0U, "");
#else
	WI_TEST_ASSERT_EQUALS(wi_string_integer(WI_STR("9223372036854775807")), 9223372036854775807LL, "");
	WI_TEST_ASSERT_EQUALS(wi_string_integer(WI_STR("9223372036854775808")), 0LL, "");
	WI_TEST_ASSERT_EQUALS(wi_string_uinteger(WI_STR("18446744073709551615")), 18446744073709551615ULL, "");
	WI_TEST_ASSERT_EQUALS(wi_string_uinteger(WI_STR("18446744073709551616")), 0ULL, "");
#endif

	WI_TEST_ASSERT_EQUALS_WITH_ACCURACY(wi_string_float(WI_STR("3.40282346e38")), 3.40282346e38F, 0.0001, "");
	WI_TEST_ASSERT_EQUALS_WITH_ACCURACY(wi_string_float(WI_STR("3.40282347e38")), 0.0F, 0.0001, "");
	WI_TEST_ASSERT_EQUALS_WITH_ACCURACY(wi_string_double(WI_STR("1.7976931348623155e308")), 1.7976931348623155e308, 0.0001, "");
	WI_TEST_ASSERT_EQUALS_WITH_ACCURACY(wi_string_double(WI_STR("1.7976931348623160e308")), 0.0, 0.0001, "");
}



void wi_test_string_paths(void) {
	WI_TEST_ASSERT_EQUAL_INSTANCES(
		wi_string_path_components(WI_STR("/usr/local/wired")),
		wi_autorelease(wi_array_init_with_data(wi_array_alloc(),
			WI_STR("/"), WI_STR("usr"), WI_STR("local"), WI_STR("wired"), NULL)),
		"");
	
	WI_TEST_ASSERT_EQUAL_INSTANCES(
		wi_string_by_normalizing_path(WI_STR("////usr/././local/../local/../local/wired///")),
		WI_STR("/usr/local/wired"),
		"");
	
	WI_TEST_ASSERT_EQUAL_INSTANCES(
		wi_string_by_appending_path_component(WI_STR("/usr/local/"), WI_STR("/wired")),
		WI_STR("/usr/local/wired"),
		"");
	
	WI_TEST_ASSERT_EQUAL_INSTANCES(wi_string_last_path_component(WI_STR("/usr/local/wired/")), WI_STR("wired"), "");
	WI_TEST_ASSERT_EQUAL_INSTANCES(wi_string_last_path_component(WI_STR("/")), WI_STR("/"), "");
	WI_TEST_ASSERT_EQUAL_INSTANCES(wi_string_last_path_component(WI_STR("/wired/")), WI_STR("wired"), "");
	WI_TEST_ASSERT_EQUAL_INSTANCES(wi_string_by_deleting_last_path_component(WI_STR("/usr/local/wired")), WI_STR("/usr/local"), "");
	WI_TEST_ASSERT_EQUAL_INSTANCES(wi_string_by_deleting_last_path_component(WI_STR("/usr/local/wired/")), WI_STR("/usr/local"), "");
	WI_TEST_ASSERT_EQUAL_INSTANCES(wi_string_by_appending_path_extension(WI_STR("wired"), WI_STR("c")), WI_STR("wired.c"), "");
	WI_TEST_ASSERT_EQUAL_INSTANCES(wi_string_path_extension(WI_STR("wired.c")), WI_STR("c"), "");
	WI_TEST_ASSERT_EQUAL_INSTANCES(wi_string_path_extension(WI_STR("wired")), WI_STR(""), "");
	WI_TEST_ASSERT_EQUAL_INSTANCES(wi_string_by_deleting_path_extension(WI_STR("wired")), WI_STR("wired"), "");
}



void wi_test_string_null(void) {
	WI_TEST_ASSERT_EQUALS(wi_string_length(NULL), 0U, "");
	WI_TEST_ASSERT_EQUALS(strcmp(wi_string_cstring(NULL), ""), 0, "");
}



void wi_test_string_capacity(void) {
	wi_mutable_string_t		*string, *line;
	char					bytes[2100];
	wi_uinteger_t			i;
	
	/* lengths just below a power of two used to leave no room for the terminating NUL */
	memset(bytes, 'a', sizeof(bytes));
	
	string = wi_mutable_string();
	
	for(i = 0; i < sizeof(bytes); i++) {
		line = wi_string_init_with_bytes(wi_mutable_string_alloc(), bytes, i);
		WI_TEST_ASSERT_EQUALS(strlen(wi_string_cstring(line)), i, "");
		wi_release(line);
		
		WI_TEST_ASSERT_EQUALS(strlen(wi_string_cstring(string)), i, "");
		wi_mutable_string_append_bytes(string, bytes, 1);
	}
	
	string = wi_autorelease(wi_string_init_with_capacity(wi_mutable_string_alloc(), 511));
	wi_mutable_string_append_bytes(string, bytes, 511);
	WI_TEST_ASSERT_EQUALS(strlen(wi_string_cstring(string)), 511U, "");
}



void wi_test_string_no_copy(void) {
	wi_mutable_string_t		*string;
	char					buffer[] = "hello";
	
	string = wi_autorelease(wi_string_init_with_cstring_no_copy(wi_mutable_string_alloc(), buffer, false));
	wi_mutable_string_append_cstring(string, " world");
	WI_TEST_ASSERT_EQUAL_INSTANCES(string, WI_STR("hello world"), "");
	
	string = wi_autorelease(wi_string_init_with_bytes_no_copy(wi_mutable_string_alloc(), buffer, 2, false));
	WI_TEST_ASSERT_EQUAL_INSTANCES(string, WI_STR("he"), "");
}



void wi_test_string_insert(void) {
	wi_mutable_string_t		*string;
	wi_uinteger_t			i;
	
	string = wi_mutable_string_with_format(WI_STR("ad"));
	wi_mutable_string_insert_string_at_index(string, WI_STR("bc"), 1);
	WI_TEST_ASSERT_EQUAL_INSTANCES(string, WI_STR("abcd"), "");
	wi_mutable_string_insert_cstring_at_index(string, "ef", 4);
	WI_TEST_ASSERT_EQUAL_INSTANCES(string, WI_STR("abcdef"), "");
	
	string = wi_mutable_string();
	
	for(i = 0; i < 255; i++)
		wi_mutable_string_append_cstring(string, "a");
	
	/* the tail is moved within the string only */
	wi_mutable_string_insert_cstring_at_index(string, "b", 254);
	WI_TEST_ASSERT_EQUALS(wi_string_length(string), 256U, "");
	WI_TEST_ASSERT_EQUALS(wi_string_index_of_char(string, 'b', 0), 254U, "");
	
	/* the string moves in memory while it is appended to itself */
	string = wi_mutable_string_with_format(WI_STR("ab"));
	
	for(i = 0; i < 10; i++)
		wi_mutable_string_append_string(string, string);
	
	wi_mutable_string_insert_string_at_index(string, string, 1);
	WI_TEST_ASSERT_EQUALS(wi_string_length(string), 4096U, "");
	WI_TEST_ASSERT_TRUE(wi_string_has_prefix(string, WI_STR("aabab")), "");
	WI_TEST_ASSERT_TRUE(wi_string_has_suffix(string, WI_STR("babab")), "");
}



void wi_test_string_replace(void) {
	WI_TEST_ASSERT_EQUAL_INSTANCES(
		wi_string_by_replacing_string_with_string(WI_STR("a-b-c"), WI_STR("-"), WI_STR("--"), 0), WI_STR("a--b--c"), "");
	WI_TEST_ASSERT_EQUAL_INSTANCES(
		wi_string_by_replacing_string_with_string(WI_STR("abc"), WI_STR(""), WI_STR("x"), 0), WI_STR("abc"), "");
	WI_TEST_ASSERT_EQUAL_INSTANCES(
		wi_string_by_replacing_string_with_string(WI_STR("abcABC"), WI_STR("bc"), WI_STR(""), WI_STRING_CASE_INSENSITIVE), WI_STR("aA"), "");
}



void wi_test_string_whitespace(void) {
	WI_TEST_ASSERT_EQUAL_INSTANCES(wi_string_by_deleting_surrounding_whitespace(WI_STR(" \t a b\n ")), WI_STR("a b"), "");
	WI_TEST_ASSERT_EQUAL_INSTANCES(wi_string_by_deleting_surrounding_whitespace(WI_STR(" \t\n ")), WI_STR(""), "");
	WI_TEST_ASSERT_EQUAL_INSTANCES(wi_string_by_deleting_surrounding_whitespace(WI_STR("")), WI_STR(""), "");
}



void wi_test_string_embedded_nul(void) {
	wi_string_t		*string1, *string2, *copy;
	
	string1 = wi_string_with_bytes("a\0b", 3);
	string2 = wi_string_with_bytes("a\0c", 3);
	copy = wi_autorelease(wi_mutable_copy(string1));
	
	WI_TEST_ASSERT_EQUALS(wi_string_length(copy), 3U, "");
	WI_TEST_ASSERT_EQUAL_INSTANCES(copy, string1, "");
	WI_TEST_ASSERT_EQUALS(wi_hash(copy), wi_hash(string1), "");
	WI_TEST_ASSERT_FALSE(wi_is_equal(string1, string2), "");
	WI_TEST_ASSERT_FALSE(wi_is_equal(string1, WI_STR("a")), "");
	WI_TEST_ASSERT_TRUE(wi_string_compare(string1, string2) < 0, "");
	WI_TEST_ASSERT_TRUE(wi_string_compare(string1, WI_STR("a")) > 0, "");
	WI_TEST_ASSERT_TRUE(wi_string_has_suffix(string1, WI_STR("b")), "");
	WI_TEST_ASSERT_FALSE(wi_string_has_prefix(WI_STR("a"), string1), "");
	WI_TEST_ASSERT_EQUALS(wi_string_length(wi_string_by_appending_string(string1, string2)), 6U, "");
	WI_TEST_ASSERT_EQUALS(wi_string_length(wi_string_with_format(WI_STR("%@"), string1)), 3U, "");
}



void wi_test_string_backwards(void) {
	wi_range_t		range = wi_make_range(0, 3);
	
	WI_TEST_ASSERT_EQUALS(wi_string_index_of_string(WI_STR("abcabc"), WI_STR("bc"), WI_STRING_BACKWARDS), 4U, "");
	WI_TEST_ASSERT_EQUALS(wi_string_index_of_string(WI_STR("abcABC"), WI_STR("bc"), WI_STRING_BACKWARDS | WI_STRING_CASE_INSENSITIVE), 4U, "");
	WI_TEST_ASSERT_EQUALS(wi_string_index_of_string(WI_STR("a"), WI_STR("abc"), WI_STRING_BACKWARDS), WI_NOT_FOUND, "");
	
	/* a match has to lie inside of the range */
	WI_TEST_ASSERT_EQUALS(wi_string_index_of_string_in_range(WI_STR("abcabc"), WI_STR("cab"), WI_STRING_BACKWARDS, range), WI_NOT_FOUND, "");
	
	/* ranges beyond the end */
	WI_TEST_ASSERT_EQUALS(wi_string_index_of_string_in_range(WI_STR("abcabc"), WI_STR("bc"), 0, wi_make_range(2, (wi_uinteger_t) -2)), 4U, "");
	WI_TEST_ASSERT_EQUALS(wi_string_index_of_string_in_range(WI_STR("abcabc"), WI_STR("bc"), 0, wi_make_range(7, 1)), WI_NOT_FOUND, "");
}



void wi_test_string_format_long(void) {
	wi_string_t		*string;
	
	string = wi_string_with_format(WI_STR("%f"), 1e300);
	WI_TEST_ASSERT_EQUALS(wi_string_length(string), 308U, "");
	WI_TEST_ASSERT_EQUALS_WITH_ACCURACY(wi_string_double(string), 1e300, 1e290, "");
	WI_TEST_ASSERT_EQUALS(wi_string_length(wi_string_with_format(WI_STR("%200d"), 1)), 200U, "");
}



void wi_test_string_format_width(void) {
	WI_TEST_ASSERT_EQUAL_INSTANCES(wi_string_with_format(WI_STR("%*d|%-*d|%.*f|%*.*f"), 4, 1, 3, 2, 1, 1.25, 6, 2, 1.5), WI_STR("   1|2  |1.2|  1.50"), "");
	WI_TEST_ASSERT_EQUAL_INSTANCES(wi_string_with_format(WI_STR("%.*s|%*s|%d"), 2, "abc", 3, "d", 5), WI_STR("ab|  d|5"), "");
	WI_TEST_ASSERT_EQUAL_INSTANCES(wi_string_with_format(WI_STR("%.*s|%*d"), -1, "abc", -3, 1), WI_STR("abc|1  "), "");
}



void wi_test_string_normalize_path(void) {
	/* the parent of the root is the root */
	WI_TEST_ASSERT_EQUAL_INSTANCES(wi_string_by_normalizing_path(WI_STR("/..")), WI_STR("/"), "");
	WI_TEST_ASSERT_EQUAL_INSTANCES(wi_string_by_normalizing_path(WI_STR("/../etc")), WI_STR("/etc"), "");
	WI_TEST_ASSERT_EQUAL_INSTANCES(wi_string_by_normalizing_path(WI_STR("/a/../../../etc")), WI_STR("/etc"), "");
	WI_TEST_ASSERT_EQUAL_INSTANCES(wi_string_by_normalizing_path(WI_STR("//./")), WI_STR("/"), "");
	
	/* a relative path keeps its leading components */
	WI_TEST_ASSERT_EQUAL_INSTANCES(wi_string_by_normalizing_path(WI_STR("../a/./b//")), WI_STR("../a/b"), "");
	
	/* normalizing does not look up users */
	WI_TEST_ASSERT_EQUAL_INSTANCES(wi_string_by_normalizing_path(WI_STR("~/a")), WI_STR("~/a"), "");
	WI_TEST_ASSERT_EQUAL_INSTANCES(wi_string_by_normalizing_path(WI_STR("~root/")), WI_STR("~root"), "");
	WI_TEST_ASSERT_EQUAL_INSTANCES(wi_string_by_deleting_last_path_component(WI_STR("~root/a")), WI_STR("~root"), "");
}



void wi_test_string_expand_tilde(void) {
	wi_string_t		*home;
	
	home = wi_string_by_expanding_tilde_in_path(WI_STR("~"));
	
	WI_TEST_ASSERT_TRUE(wi_string_has_prefix(home, WI_STR("/")), "");
	WI_TEST_ASSERT_EQUAL_INSTANCES(wi_string_by_expanding_tilde_in_path(WI_STR("~/a")), wi_string_by_appending_path_component(home, WI_STR("a")), "");
#ifndef _WIN32
	WI_TEST_ASSERT_TRUE(wi_string_has_suffix(wi_string_by_expanding_tilde_in_path(WI_STR("~root/a")), WI_STR("root/a")), "");
	WI_TEST_ASSERT_FALSE(wi_string_has_prefix(wi_string_by_expanding_tilde_in_path(WI_STR("~root/a")), WI_STR("~")), "");
#endif
	WI_TEST_ASSERT_EQUAL_INSTANCES(wi_string_by_expanding_tilde_in_path(WI_STR("~no such user/a")), WI_STR("~no such user/a"), "");
	WI_TEST_ASSERT_EQUAL_INSTANCES(wi_string_by_expanding_tilde_in_path(WI_STR("/~root")), WI_STR("/~root"), "");
}



void wi_test_string_last_path_component(void) {
	WI_TEST_ASSERT_EQUAL_INSTANCES(wi_string_last_path_component(WI_STR("a//")), WI_STR("a"), "");
	WI_TEST_ASSERT_EQUAL_INSTANCES(wi_string_last_path_component(WI_STR("/a/b//")), WI_STR("b"), "");
	WI_TEST_ASSERT_EQUAL_INSTANCES(wi_string_last_path_component(WI_STR("//")), WI_STR("/"), "");
	WI_TEST_ASSERT_EQUAL_INSTANCES(wi_string_last_path_component(WI_STR("")), WI_STR(""), "");
}



void wi_test_string_utf8(void) {
	static const struct {
		const char		*input;
		const char		*output;		/* NULL if the input is valid */
	} samples[] = {
		{ "",									NULL },
		{ "hello world",						NULL },
		{ "\1\4\34\177",						NULL },
		
		/* first and last characters of each length */
		{ "\302\200 \337\277",					NULL },
		{ "\340\240\200 \355\237\277",			NULL },
		{ "\356\200\200 \357\277\277",			NULL },
		{ "\360\220\200\200 \364\217\277\277",	NULL },
		
		/* bytes that never occur */
		{ "\300\200",							REPLACED REPLACED },
		{ "\301\277",							REPLACED REPLACED },
		{ "\365\200\200\200",					REPLACED REPLACED REPLACED REPLACED },
		{ "\376",								REPLACED },
		{ "\377",								REPLACED },
		
		/* overlong forms */
		{ "\340\237\277",						REPLACED REPLACED REPLACED },
		{ "\360\217\277\277",					REPLACED REPLACED REPLACED REPLACED },
		
		/* surrogates */
		{ "\355\240\200",						REPLACED REPLACED REPLACED },
		{ "\355\277\277",						REPLACED REPLACED REPLACED },
		
		/* above U+10FFFF */
		{ "\364\220\200\200",					REPLACED REPLACED REPLACED REPLACED },
		
		/* missing and surplus bytes */
		{ "\303",								REPLACED },
		{ "\342\202",							REPLACED REPLACED },
		{ "\360\237\230",						REPLACED REPLACED REPLACED },
		{ "\200",								REPLACED },
		{ "\303\244\244",						"\303\244" REPLACED },
		{ "\303a",								REPLACED "a" },
		{ "\342\202a",							REPLACED REPLACED "a" },
		{ "\342\303\244",						REPLACED "\303\244" },
		{ "\360\237\230\303\244",				REPLACED REPLACED REPLACED "\303\244" },
		
		/* across the words that are read at once */
		{ "1234567\303\244",					NULL },
		{ "12345678\3031234567890",				"12345678" REPLACED "1234567890" },
		{ "M\374ller sagt \204Gr\374\337e\223",	"M" REPLACED "ller sagt " REPLACED "Gr" REPLACED REPLACED "e" REPLACED },
	};
	wi_string_t		*input, *output;
	wi_uinteger_t	i;
	
	for(i = 0; i < WI_ARRAY_SIZE(samples); i++) {
		input	= wi_string_with_cstring(samples[i].input);
		output	= samples[i].output ? wi_string_with_cstring(samples[i].output) : input;
		
		WI_TEST_ASSERT_EQUALS(wi_string_is_utf8(input), samples[i].output == NULL, "%@", input);
		WI_TEST_ASSERT_EQUAL_INSTANCES(wi_string_by_replacing_invalid_utf8(input), output, "");
	}
	
	WI_TEST_ASSERT_TRUE(wi_string_is_utf8(wi_string_with_bytes("a\0b", 3)), "");
	WI_TEST_ASSERT_EQUAL_INSTANCES(wi_string_by_replacing_invalid_utf8(wi_string_with_bytes("a\0\377", 3)),
								   wi_string_with_bytes("a\0" REPLACED, 5), "");
}



void wi_test_string_utf8_all_characters(void) {
	wi_pool_t		*pool;
	char			bytes[4];
	wi_uinteger_t	length;
	uint32_t		ch;
	
	pool = wi_pool_init(wi_pool_alloc());
	
	for(ch = 0; ch < 0x120000; ch++) {
		if(ch < 0x80) {
			length = 1;
			bytes[0] = ch;
		} else {
			length = (ch < 0x800) ? 2 : (ch < 0x10000) ? 3 : 4;
			bytes[0] = (0xF00 >> length) | (ch >> (6 * (length - 1)));
			bytes[1] = 0x80 | ((ch >> (6 * (length - 2))) & 0x3F);
			
			if(length > 2)
				bytes[2] = 0x80 | ((ch >> (6 * (length - 3))) & 0x3F);
			
			if(length > 3)
				bytes[3] = 0x80 | (ch & 0x3F);
		}
		
		WI_TEST_ASSERT_EQUALS(wi_string_is_utf8(wi_string_with_bytes(bytes, length)),
							  (ch < 0xD800 || ch > 0xDFFF) && ch <= 0x10FFFF, "U+%04X", ch);
		
		if(ch % 1000 == 0)
			wi_pool_drain(pool);
	}
	
	wi_release(pool);
}



void wi_test_string_write_to_file(void) {
	wi_string_t		*path, *string;
	
	path = wi_fs_temporary_path_with_template(WI_STR(WI_TEST_FOLDER "/libwired-tests.XXXXXXXX"));
	string = wi_string_with_bytes("a\0b", 3);
	
	WI_TEST_ASSERT_TRUE(wi_string_write_to_file(string, path), "%m");
	WI_TEST_ASSERT_EQUAL_INSTANCES(wi_autorelease(wi_string_init_with_contents_of_file(wi_string_alloc(), path)), string, "");
	WI_TEST_ASSERT_TRUE(wi_fs_delete_path(path), "%m");
	
	WI_TEST_ASSERT_FALSE(wi_string_write_to_file(string, WI_STR("/nonexistent/file")), "");
}
