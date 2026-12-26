/* $Id$ */

/*
 *  Copyright (c) 2003-2007 Axel Andersson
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

#include "config.h"

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <wired/wired.h>

#include "protocol.h"
#include "text.h"

#define WD_TEST(expression)			wd_test((expression), #expression, __LINE__)


static void							wd_test(wi_boolean_t, const char *, int);
static wi_string_t *				wd_test_message(uint32_t, wi_uinteger_t);
static void							wd_test_protocol(void);
static void							wd_test_text(void);
static void							wd_test_line(void);


static int							wd_tests_failed;


/* Tests of the parts of wired that need no server */
int main(int argc, const char **argv) {
	wi_pool_t		*pool;
	
	wi_initialize();
	wi_load(argc, argv);
	
	pool = wi_pool_init(wi_pool_alloc());
	
	wd_test_protocol();
	wd_test_text();
	wd_test_line();
	
	wi_release(pool);
	
	return (wd_tests_failed == 0) ? EXIT_SUCCESS : EXIT_FAILURE;
}



static void wd_test(wi_boolean_t passed, const char *expression, int line) {
	if(!passed) {
		printf("line %d: %s\n", line, expression);
		
		wd_tests_failed++;
	}
}



static wi_string_t * wd_test_message(uint32_t number, wi_uinteger_t fields) {
	wi_mutable_string_t		*string;
	
	string = wi_mutable_string_with_format(WI_STR("%u x"), number);
	
	while(--fields > 0)
		wi_mutable_string_append_string(string, WI_STR("\34x"));
	
	wi_mutable_string_append_string(string, WI_STR("\4"));
	
	return string;
}



static void wd_test_protocol(void) {
	static const uint32_t	messages[][2] = {
		{ 200, 7 }, { 201, 1 }, { 300, 3 }, { 302, 11 }, { 308, 17 }, { 310, 11 }, { 341, 6 }, { 400, 3 }, { 401, 2 },
		{ 402, 7 }, { 500, 1 }, { 516, 1 }, { 523, 1 }, { 600, 26 }, { 602, 23 }, { 621, 1 }
	};
	static const uint32_t	unknown[] = { 0, 199, 204, 210, 211, 312, 350, 380, 403, 405, 524, 540, 541, 542, 640, 700 };
	uint32_t				number, fields;
	wi_uinteger_t			i;
	
	for(i = 0; i < WI_ARRAY_SIZE(messages); i++) {
		number = messages[i][0];
		fields = messages[i][1];
		
		WD_TEST(wd_protocol_message_is_plain(number, wd_test_message(number, fields)));
		WD_TEST(!wd_protocol_message_is_plain(number, wd_test_message(number, fields + 1)));
		
		if(fields > 1)
			WD_TEST(!wd_protocol_message_is_plain(number, wd_test_message(number, fields - 1)));
	}
	
	for(i = 0; i < WI_ARRAY_SIZE(unknown); i++)
		WD_TEST(!wd_protocol_message_is_plain(unknown[i], wd_test_message(unknown[i], 1)));
	
	/* a name can contain a separator */
	WD_TEST(wd_protocol_message_is_plain(410, wd_test_message(410, 6)));
}



static void wd_test_text(void) {
	static const char		*valid[] = {
		"", "text", "\302\240", "\303\237", "\342\200\247", "\342\200\252", "\360\237\230\200", "\357\277\275"
	};
	static const char		*invalid[] = {
		"\1", "a\rb", "\33[2J", "\34", "\37", "\177", "\302\200", "a\302\205", "\302\237", "\342\200\250", "\342\200\251"
	};
	wi_uinteger_t			i;
	
	for(i = 0; i < WI_ARRAY_SIZE(valid); i++) {
		WD_TEST(wd_text_is_valid(wi_string_with_cstring(valid[i]), true));
		WD_TEST(wd_text_is_valid(wi_string_with_cstring(valid[i]), false));
	}
	
	for(i = 0; i < WI_ARRAY_SIZE(invalid); i++) {
		WD_TEST(!wd_text_is_valid(wi_string_with_cstring(invalid[i]), true));
		WD_TEST(!wd_text_is_valid(wi_string_with_cstring(invalid[i]), false));
	}
	
	WD_TEST(wd_text_is_valid(WI_STR("a\n\tb"), true));
	WD_TEST(!wd_text_is_valid(WI_STR("a\nb"), false));
	WD_TEST(!wd_text_is_valid(WI_STR("a\tb"), false));
}



static void wd_test_line(void) {
	static const char		*lines[][2] = {
		{ "", "" },
		{ "text", "text" },
		{ "a\r\nb\rc\nd", "a b c d" },
		{ "a\n\nb\n\r", "a  b  " },
		{ "\ta\33b\177", " a b " },
		{ "\302\205\342\200\250x\342\200\251", "  x " },
		{ "\303\237\342\200\247\360\237\230\200", "\303\237\342\200\247\360\237\230\200" }
	};
	static const char		*texts[][2] = {
		{ "a\n\tb\n", "a\n\tb\n" },
		{ "a\r\nb\rc\n\rd", "a\nb\nc\n\nd" },
		{ "\33[2J\302\205\342\200\250\303\237", " [2J  \303\237" }
	};
	wi_uinteger_t			i;
	
	for(i = 0; i < WI_ARRAY_SIZE(texts); i++)
		WD_TEST(wi_is_equal(wd_text_lines(wi_string_with_cstring(texts[i][0])), wi_string_with_cstring(texts[i][1])));
	
	for(i = 0; i < WI_ARRAY_SIZE(lines); i++)
		WD_TEST(wi_is_equal(wd_text_line(wi_string_with_cstring(lines[i][0]), 100), wi_string_with_cstring(lines[i][1])));
	
	WD_TEST(wi_is_equal(wd_text_line(WI_STR("abc"), 3), WI_STR("abc")));
	WD_TEST(wi_is_equal(wd_text_line(WI_STR("abcd"), 3), WI_STR("abc")));
	WD_TEST(wi_is_equal(wd_text_line(WI_STR("ab\303\237"), 3), WI_STR("ab")));
	WD_TEST(wi_is_equal(wd_text_line(WI_STR("ab\303\237"), 4), WI_STR("ab\303\237")));
	WD_TEST(wi_is_equal(wd_text_line(WI_STR("\360\237\230\200"), 3), WI_STR("")));
	
	WD_TEST(wi_is_equal(wd_text_by_replacing_bytes(WI_STR("a\34b\35"), "\34\35"), WI_STR("a b ")));
	WD_TEST(wi_is_equal(wd_text_by_replacing_bytes(WI_STR("a\34b"), "\35"), WI_STR("a\34b")));
}
