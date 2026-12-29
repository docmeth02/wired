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

#include <string.h>
#include <wired/wired.h>

WI_TEST_EXPORT void						wi_test_data_append(void);
WI_TEST_EXPORT void						wi_test_data_get_bytes(void);
WI_TEST_EXPORT void						wi_test_data_files(void);
WI_TEST_EXPORT void						wi_test_data_base64(void);



void wi_test_data_append(void) {
	wi_mutable_data_t	*mutable_data;
	wi_data_t			*data;
	char				bytes[2] = "ab";
	
	data = wi_data_with_bytes("ab", 2);
	
	WI_TEST_ASSERT_EQUAL_INSTANCES(wi_data_by_appending_bytes(data, "cd", 2), wi_data_with_bytes("abcd", 4), "");
	WI_TEST_ASSERT_EQUAL_INSTANCES(wi_data_by_appending_data(data, data), wi_data_with_bytes("abab", 4), "");
	WI_TEST_ASSERT_EQUALS(wi_data_length(data), 2U, "");
	
	/* the bytes belong to the caller and must not be reallocated */
	mutable_data = wi_autorelease(wi_data_init_with_bytes_no_copy(wi_mutable_data_alloc(), bytes, sizeof(bytes), false));
	wi_mutable_data_append_bytes(mutable_data, "cd", 2);
	WI_TEST_ASSERT_EQUAL_INSTANCES(mutable_data, wi_data_with_bytes("abcd", 4), "");
}



void wi_test_data_get_bytes(void) {
	char	bytes[8];
	
	memset(bytes, 0, sizeof(bytes));
	wi_data_get_bytes(wi_data_with_bytes("abc", 3), bytes, sizeof(bytes));
	
	WI_TEST_ASSERT_EQUALS(memcmp(bytes, "abc\0\0\0\0\0", sizeof(bytes)), 0, "");
}



void wi_test_data_files(void) {
	wi_string_t		*path;
	wi_data_t		*data;
	
	path = wi_fs_temporary_path_with_template(WI_STR(WI_TEST_FOLDER "/libwired-tests.XXXXXXXX"));
	data = wi_data_with_random_bytes(100000);
	
	WI_TEST_ASSERT_TRUE(wi_data_write_to_file(data, path), "%m");
	WI_TEST_ASSERT_EQUAL_INSTANCES(wi_data_with_contents_of_file(path), data, "");
	WI_TEST_ASSERT_TRUE(wi_fs_delete_path(path), "%m");
	
	/* reading a directory fails */
	WI_TEST_ASSERT_NULL(wi_data_with_contents_of_file(WI_STR(WI_TEST_FOLDER)), "");
}



void wi_test_data_base64(void) {
	wi_uinteger_t	i;
	wi_data_t		*data;
	
	for(i = 0; i < 100; i++) {
		data = wi_data_with_random_bytes(i);
		
		WI_TEST_ASSERT_EQUAL_INSTANCES(wi_data_with_base64(wi_data_base64(data)), data, "");
	}
	
	WI_TEST_ASSERT_EQUALS(wi_data_length(wi_data_with_base64(WI_STR("="))), 0U, "");
	WI_TEST_ASSERT_EQUALS(wi_data_length(wi_data_with_base64(WI_STR("a==="))), 0U, "");
	WI_TEST_ASSERT_EQUALS(wi_data_length(wi_data_with_base64(WI_STR("!!!!"))), 0U, "");
}
