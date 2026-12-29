/* $Id$ */

/*
 *  Copyright (c) 2008-2009 Axel Andersson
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

#include "test.h"

WI_TEST_EXPORT void						wi_test_timer(void);
WI_TEST_EXPORT void						wi_test_timer_repeats(void);
WI_TEST_EXPORT void						wi_test_timer_invalidate(void);
WI_TEST_EXPORT void						wi_test_timer_threads(void);
WI_TEST_EXPORT void						wi_test_timer_set_clock(void);
WI_TEST_EXPORT void						wi_test_condition_lock_set_clock(void);


#ifdef WI_PTHREADS
#define _WI_TEST_TIMER_THREADS			4
#define _WI_TEST_TIMER_TIMERS			4
#define _WI_TEST_TIMER_CHANGES			3000


static void								_wi_test_timer_function(wi_timer_t *);
static void								_wi_test_timer_repeats_function(wi_timer_t *);
static void								_wi_test_timer_count_function(wi_timer_t *);
static void								_wi_test_timer_fail_function(wi_timer_t *);
static void								_wi_test_timer_invalidate_function(wi_timer_t *);
static void								_wi_test_timer_reschedule_function(wi_timer_t *);
static void								_wi_test_timer_thread(wi_runtime_instance_t *);


static wi_uinteger_t					_wi_test_timer_hits;
static _Atomic wi_uinteger_t			_wi_test_timer_count, _wi_test_timer_failures;
static wi_condition_lock_t				*_wi_test_timer_lock;

static wi_timer_t						*_wi_test_timer_timers[_WI_TEST_TIMER_TIMERS];
static _Atomic wi_uinteger_t			_wi_test_timer_threads;
#endif


void wi_test_timer(void) {
#ifdef WI_PTHREADS
	wi_timer_t		*timer;
	
	_wi_test_timer_lock = wi_autorelease(wi_condition_lock_init_with_condition(wi_condition_lock_alloc(), 0));
	
	timer = wi_autorelease(wi_timer_init_with_function(wi_timer_alloc(), _wi_test_timer_function, 0.001, false));
	wi_timer_schedule(timer);
	
	if(wi_condition_lock_lock_when_condition(_wi_test_timer_lock, 1, 1.0)) {
		WI_TEST_ASSERT_EQUALS(_wi_test_timer_hits, 5U, "");
		wi_condition_lock_unlock(_wi_test_timer_lock);
	} else {
		WI_TEST_FAIL("Timed out waiting for timer, currently at %u %s",
			_wi_test_timer_hits, _wi_test_timer_hits == 1 ? "hit" : "hits");
	}
#endif
}



void wi_test_timer_repeats(void) {
#ifdef WI_PTHREADS
	wi_timer_t		*timer;
	
	/* invalidating a repeating timer in its own function has to stop it */
	_wi_test_timer_count = 0;
	
	timer = wi_autorelease(wi_timer_init_with_function(wi_timer_alloc(), _wi_test_timer_repeats_function, 0.005, true));
	wi_timer_schedule(timer);
	wi_thread_sleep(0.2);
	
	WI_TEST_ASSERT_EQUALS(_wi_test_timer_count, 3U, "");
#endif
}



void wi_test_timer_invalidate(void) {
#ifdef WI_PTHREADS
	wi_timer_t		*timer1, *timer2;
	
	_wi_test_timer_count = 0;
	
	/* the timers have to be sorted by the time they fire at */
	timer1 = wi_autorelease(wi_timer_init_with_function(wi_timer_alloc(), _wi_test_timer_count_function, 60.0, false));
	timer2 = wi_autorelease(wi_timer_init_with_function(wi_timer_alloc(), _wi_test_timer_count_function, 0.05, false));
	wi_timer_schedule(timer1);
	wi_timer_schedule(timer2);
	wi_thread_sleep(0.3);
	WI_TEST_ASSERT_EQUALS(_wi_test_timer_count, 1U, "");
	
	wi_timer_reschedule(timer1, 0.1);
	wi_timer_invalidate(timer1);
	wi_thread_sleep(0.3);
	WI_TEST_ASSERT_EQUALS(_wi_test_timer_count, 1U, "");
#endif
}



/* several threads change the same timers while these fire and change themselves */
void wi_test_timer_threads(void) {
#ifdef WI_PTHREADS
	static wi_timer_func_t	*functions[_WI_TEST_TIMER_TIMERS] = {
		_wi_test_timer_count_function,
		_wi_test_timer_count_function,
		_wi_test_timer_invalidate_function,
		_wi_test_timer_reschedule_function
	};
	wi_uinteger_t			i, fired;
	
	_wi_test_timer_count = 0;
	_wi_test_timer_threads = _WI_TEST_TIMER_THREADS;
	
	for(i = 0; i < _WI_TEST_TIMER_TIMERS; i++)
		_wi_test_timer_timers[i] = wi_autorelease(wi_timer_init_with_function(wi_timer_alloc(), functions[i], 0.001, i > 0));
	
	for(i = 0; i < _WI_TEST_TIMER_THREADS; i++)
		WI_TEST_ASSERT_TRUE(wi_thread_create_thread(_wi_test_timer_thread, wi_number_with_integer(i)), "%m");
	
	for(i = 0; i < 6000 && _wi_test_timer_threads > 0; i++)
		wi_thread_sleep(0.01);
	
	WI_TEST_ASSERT_EQUALS(_wi_test_timer_threads, 0U, "");
	WI_TEST_ASSERT_TRUE(_wi_test_timer_count > 0, "");
	
	for(i = 0; i < _WI_TEST_TIMER_TIMERS; i++)
		wi_timer_invalidate(_wi_test_timer_timers[i]);
	
	/* a function that was running may still end */
	wi_thread_sleep(0.1);
	fired = _wi_test_timer_count;
	wi_thread_sleep(0.1);
	WI_TEST_ASSERT_EQUALS(_wi_test_timer_count, fired, "");
	
	/* each of them still works, once for each time it is scheduled */
	for(i = 0; i < _WI_TEST_TIMER_TIMERS; i++)
		wi_timer_reschedule(_wi_test_timer_timers[i], (i == 1) ? 60.0 : 0.01);
	
	for(i = 0; i < 500 && _wi_test_timer_count < fired + 3; i++)
		wi_thread_sleep(0.01);
	
	wi_thread_sleep(0.05);
	WI_TEST_ASSERT_EQUALS(_wi_test_timer_count, fired + 3, "");
	wi_timer_invalidate(_wi_test_timer_timers[1]);
#endif
}



/* timers neither stop when somebody sets the clock back, nor fire too early when it is set forward */
void wi_test_timer_set_clock(void) {
#ifdef WI_PTHREADS
	wi_timer_t		*timer1, *timer2;
	wi_uinteger_t	i, count;
	
	_wi_test_timer_count = 0;
	
	timer1 = wi_autorelease(wi_timer_init_with_function(wi_timer_alloc(), _wi_test_timer_count_function, 0.01, true));
	timer2 = wi_autorelease(wi_timer_init_with_function(wi_timer_alloc(), _wi_test_timer_fail_function, 60.0, false));
	wi_timer_schedule(timer1);
	wi_timer_schedule(timer2);
	
	for(i = 0; i < 3; i++) {
		wi_test_clock_offset = (i == 0) ? -3600 : (i == 1) ? 3600 : 0;
		wi_thread_sleep(0.1);
		count = _wi_test_timer_count;
		wi_thread_sleep(0.5);
		WI_TEST_ASSERT_TRUE(_wi_test_timer_count > count, "with an offset of %d", wi_test_clock_offset);
	}
	
	wi_timer_invalidate(timer1);
	wi_timer_invalidate(timer2);
	WI_TEST_ASSERT_EQUALS(_wi_test_timer_failures, 0U, "");
#endif
}



void wi_test_condition_lock_set_clock(void) {
#ifdef WI_PTHREADS
	wi_condition_lock_t		*lock;
	wi_time_interval_t		interval;
	
	lock = wi_autorelease(wi_condition_lock_init_with_condition(wi_condition_lock_alloc(), 0));
	
	/* set back, so that a deadline by this clock is over at once */
	wi_test_clock_offset = -3600;
	interval = wi_monotonic_time_interval();
	
	WI_TEST_ASSERT_FALSE(wi_condition_lock_lock_when_condition(lock, 1, 0.3), "");
	
	interval = wi_monotonic_time_interval() - interval;
	wi_test_clock_offset = 0;
	
	WI_TEST_ASSERT_TRUE(interval > 0.29 && interval < 5.0, "%f", interval);
#endif
}



#ifdef WI_PTHREADS

static void _wi_test_timer_function(wi_timer_t *timer) {
	wi_condition_lock_lock(_wi_test_timer_lock);
	
	if(++_wi_test_timer_hits == 5) {
		wi_timer_invalidate(timer);
		wi_condition_lock_unlock_with_condition(_wi_test_timer_lock, 1);
	} else {
		wi_timer_schedule(timer);
		wi_condition_lock_unlock_with_condition(_wi_test_timer_lock, 0);
	}
}



static void _wi_test_timer_repeats_function(wi_timer_t *timer) {
	if(++_wi_test_timer_count == 3)
		wi_timer_invalidate(timer);
}



static void _wi_test_timer_count_function(wi_timer_t *timer) {
	_wi_test_timer_count++;
}



static void _wi_test_timer_fail_function(wi_timer_t *timer) {
	_wi_test_timer_failures++;
}



static void _wi_test_timer_invalidate_function(wi_timer_t *timer) {
	_wi_test_timer_count++;
	wi_timer_invalidate(timer);
}



/* only as long as the threads run, or it would never end */
static void _wi_test_timer_reschedule_function(wi_timer_t *timer) {
	_wi_test_timer_count++;
	
	if(_wi_test_timer_threads > 0)
		wi_timer_reschedule(timer, 0.001);
	else
		wi_timer_invalidate(timer);
}



static void _wi_test_timer_thread(wi_runtime_instance_t *argument) {
	wi_pool_t		*pool;
	wi_timer_t		*timer;
	wi_uinteger_t	i;
	
	pool = wi_pool_init(wi_pool_alloc());
	
	for(i = wi_number_integer(argument); i < _WI_TEST_TIMER_CHANGES; i++) {
		timer = _wi_test_timer_timers[i % _WI_TEST_TIMER_TIMERS];
		
		if(i % 7 == 0)
			wi_timer_invalidate(timer);
		else if(i % 3 == 0)
			wi_timer_schedule(timer);
		else
			wi_timer_reschedule(timer, 0.001 * (i % 5));
		
		/* lets them fire in between */
		if(i % 10 == 0)
			wi_thread_sleep(0.001);
	}
	
	wi_release(pool);
	
	_wi_test_timer_threads--;
}

#endif
