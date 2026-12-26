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

#include <wired/wired.h>

WI_TEST_EXPORT void						wi_test_array_ranges(void);
WI_TEST_EXPORT void						wi_test_array_by_adding_data(void);



void wi_test_array_ranges(void) {
	wi_array_t		*array;
	void			*data[2];
	
	array = wi_array_with_data(WI_STR("a"), WI_STR("b"), WI_STR("c"), NULL);
	
	WI_TEST_ASSERT_EQUAL_INSTANCES(wi_array_subarray_with_range(array, wi_make_range(1, 2)), wi_array_with_data(WI_STR("b"), WI_STR("c"), NULL), "");
	WI_TEST_ASSERT_EQUALS(wi_array_count(wi_array_subarray_with_range(array, wi_make_range(0, 0))), 0U, "");
	WI_TEST_ASSERT_EQUALS(wi_array_count(wi_array_subarray_with_range(array, wi_make_range(3, 0))), 0U, "");
	
	wi_array_get_data_in_range(array, data, wi_make_range(1, 2));
	WI_TEST_ASSERT_EQUAL_INSTANCES(data[0], WI_STR("b"), "");
	WI_TEST_ASSERT_EQUAL_INSTANCES(data[1], WI_STR("c"), "");
}



void wi_test_array_by_adding_data(void) {
	wi_array_t		*array;
	
	array = wi_array_with_data(WI_STR("a"), NULL);
	
	WI_TEST_ASSERT_EQUAL_INSTANCES(wi_array_by_adding_data(array, WI_STR("b")), wi_array_with_data(WI_STR("a"), WI_STR("b"), NULL), "");
	WI_TEST_ASSERT_EQUAL_INSTANCES(wi_array_by_adding_data_from_array(array, array), wi_array_with_data(WI_STR("a"), WI_STR("a"), NULL), "");
	WI_TEST_ASSERT_EQUALS(wi_array_count(array), 1U, "");
}
