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

WI_TEST_EXPORT void						wi_test_terminal_strings(void);
WI_TEST_EXPORT void						wi_test_terminal_buffers(void);


#ifdef WI_TERMCAP
static wi_terminal_t *					_wi_test_terminal(void);
#endif



#ifdef WI_TERMCAP

static wi_terminal_t * _wi_test_terminal(void) {
	wi_terminal_t		*terminal;
	
	WI_TEST_ASSERT_NULL(wi_terminal_init_with_type(wi_terminal_alloc(), WI_STR("no such terminal")), "");
	
	/* has none of the capabilities that are used */
	terminal = wi_autorelease(wi_terminal_init_with_type(wi_terminal_alloc(), WI_STR("dumb")));
	
	WI_TEST_ASSERT_NOT_NULL(terminal, "%m");
	
	wi_terminal_set_size(terminal, wi_make_size(10, 5));
	
	return terminal;
}

#endif



void wi_test_terminal_strings(void) {
#ifdef WI_TERMCAP
	wi_terminal_t		*terminal;
	
	terminal = _wi_test_terminal();
	
	WI_TEST_ASSERT_EQUAL_INSTANCES(wi_terminal_string_by_adjusting_to_fit_width(terminal, WI_STR("hello")), WI_STR("hello     "), "");
	WI_TEST_ASSERT_EQUAL_INSTANCES(wi_terminal_string_by_adjusting_to_fit_width(terminal, WI_STR("hello world!")), WI_STR("hello worl"), "");
	WI_TEST_ASSERT_EQUAL_INSTANCES(wi_terminal_string_by_adjusting_to_fit_width(terminal, WI_STR("\33[1mhello\33[0m")), WI_STR("\33[1mhello\33[0m     "), "");
	
	/* an unfinished escape sequence */
	WI_TEST_ASSERT_EQUAL_INSTANCES(wi_terminal_string_by_adjusting_to_fit_width(terminal, WI_STR("hello\33[1")), WI_STR("hello\33[1     "), "");
#endif
}



void wi_test_terminal_buffers(void) {
#ifdef WI_TERMCAP
	wi_terminal_t			*terminal;
	wi_terminal_buffer_t	*buffer;
	
	terminal	= _wi_test_terminal();
	buffer		= wi_terminal_buffer_init_with_terminal(wi_terminal_buffer_alloc(), terminal);
	
	wi_terminal_add_buffer(terminal, buffer);
	wi_terminal_buffer_printf(buffer, WI_STR("hello world, hello world"));
	WI_TEST_ASSERT_EQUALS(wi_terminal_buffer_lines(buffer), 3U, "");
	
	/* some terminals report this */
	wi_terminal_set_size(terminal, wi_make_size(0, 0));
	WI_TEST_ASSERT_TRUE(wi_terminal_size(terminal).width > 0, "");
	WI_TEST_ASSERT_EQUALS(wi_terminal_buffer_lines(buffer), 1U, "");
	
	wi_terminal_set_active_buffer(terminal, buffer);
	wi_terminal_remove_buffer(terminal, buffer);
	WI_TEST_ASSERT_NULL(wi_terminal_active_buffer(terminal), "");
	
	wi_release(buffer);
#endif
}
