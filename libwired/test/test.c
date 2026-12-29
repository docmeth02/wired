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

#include <sys/time.h>
#include <signal.h>
#include <time.h>

#include <wired/wired.h>

#include "test.h"
#include "test/testlist.h"

wi_string_t				*wi_test_fixture_path;
_Atomic int				wi_test_clock_offset;



/* the clock of libwired, which is linked statically */
int gettimeofday(struct timeval *tv, void *tz) {
	struct timespec	ts;
	
	clock_gettime(CLOCK_REALTIME, &ts);
	
	tv->tv_sec = ts.tv_sec + wi_test_clock_offset;
	tv->tv_usec = (suseconds_t) (ts.tv_nsec / 1000);
	
	return 0;
}



int main(int argc, const char **argv) {
	wi_pool_t		*pool;
	
	wi_initialize();
	wi_load(argc, argv);
	
	wi_log_plain = true;
	wi_log_level = WI_LOG_DEBUG;
	
	/* as in the programs: closing a TLS connection that was cut writes to it, which would end this one on Linux */
	signal(SIGPIPE, SIG_IGN);
	
	pool = wi_pool_init(wi_pool_alloc());

	wi_tests_start();
	
	wi_test_fixture_path = wi_string_by_appending_path_component(WI_STR(WI_TEST_ROOT), WI_STR("fixture"));
	
#include "test/testlist.inc"

	wi_tests_stop_and_report();
	
	wi_release(pool);
	
	/* an unknown test name must not count as success */
	return (wi_tests_failed > 0 || wi_tests_passed == 0);
}
