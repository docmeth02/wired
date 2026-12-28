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

#include <sys/time.h>
#include <math.h>
#include <stdio.h>
#include <time.h>
#include <unistd.h>
#include <wired/wired.h>

#include "connections.h"
#include "logins.h"

#define WD_TEST(expression)			wd_test((expression), #expression, __LINE__)


static void							wd_test(wi_boolean_t, const char *, int);
static void							wd_test_set_clock(void);


static wi_uinteger_t				wd_test_failures;

/* how far the clock is ahead */
static time_t						wd_test_clock_offset;


/* Tests of the parts of wired that need no server */
int main(int argc, const char **argv) {
	wi_pool_t		*pool;
	
	wi_initialize();
	wi_load(argc, argv);
	
	pool = wi_pool_init(wi_pool_alloc());
	
	wd_test_set_clock();
	
	wi_release(pool);
	
	printf("%u failures\n", (unsigned int) wd_test_failures);
	
	return (wd_test_failures == 0) ? 0 : 1;
}



static void wd_test(wi_boolean_t result, const char *expression, int line) {
	if(!result) {
		printf("line %d: %s\n", line, expression);
		
		wd_test_failures++;
	}
}



#pragma mark -

/* takes the place of the function of the system, also for libwired */
int gettimeofday(struct timeval *tv, void *tz) {
	struct timespec	ts;
	
	clock_gettime(CLOCK_REALTIME, &ts);
	
	tv->tv_sec = ts.tv_sec + wd_test_clock_offset;
	tv->tv_usec = (suseconds_t) (ts.tv_nsec / 1000);
	
	return 0;
}



/* The refusals only need this of all that belongs to connections */
wi_string_t * wd_connections_client_for_ip(wi_string_t *ip) {
	return ip;
}



#pragma mark -

/* Nobody waits longer or shorter because somebody has set the clock */
static void wd_test_set_clock(void) {
	static const int	offsets[] = { 0, 86400, -86400 };
	wi_string_t			*ip = WI_STR("192.0.2.1");
	wi_uinteger_t		i;
	
	wd_logins_init();
	
	for(i = 0; i < 5; i++)
		wd_logins_add_failure_for_ip(ip);
	
	for(i = 0; i < WI_ARRAY_SIZE(offsets); i++) {
		wd_test_clock_offset = offsets[i];
		
		WD_TEST(fabs(wi_time_interval() - time(NULL) - offsets[i]) < 60.0);
		WD_TEST(wd_logins_ip_is_refused(ip));
	}
	
	/* the clock is still a day behind */
	sleep(6);
	
	WD_TEST(!wd_logins_ip_is_refused(ip));
}
