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

WI_TEST_EXPORT void						wi_test_file_read(void);
WI_TEST_EXPORT void						wi_test_file_read_to_string(void);
WI_TEST_EXPORT void						wi_test_file_read_failure(void);
WI_TEST_EXPORT void						wi_test_file_descriptors(void);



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
	file = wi_file_for_reading(WI_STR("/tmp"));
	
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
