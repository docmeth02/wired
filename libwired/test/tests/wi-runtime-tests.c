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

#include <errno.h>
#include <math.h>
#include <wired/wired.h>
#include <wired/wi-private.h>

WI_TEST_EXPORT void						wi_test_runtime_initialize(void);

WI_TEST_EXPORT void						wi_test_runtime_info(void);
WI_TEST_EXPORT void						wi_test_runtime_functions(void);
WI_TEST_EXPORT void						wi_test_runtime_pool(void);
WI_TEST_EXPORT void						wi_test_runtime_retain(void);
WI_TEST_EXPORT void						wi_test_runtime_retain_many(void);
WI_TEST_EXPORT void						wi_test_runtime_pool_autorelease_in_dealloc(void);
WI_TEST_EXPORT void						wi_test_runtime_thread_argument(void);
WI_TEST_EXPORT void						wi_test_runtime_thread_dictionary(void);
WI_TEST_EXPORT void						wi_test_runtime_hash(void);
WI_TEST_EXPORT void						wi_test_runtime_backtrace(void);



struct _wi_runtimetest {
	wi_runtime_base_t					base;
	
	wi_uinteger_t						value;
	wi_boolean_t						sets_error;
};
typedef struct _wi_runtimetest			_wi_runtimetest_t;
typedef struct _wi_runtimetest			_wi_mutable_runtimetest_t;


static _wi_runtimetest_t *				_wi_runtimetest_alloc(void);
static _wi_runtimetest_t *				_wi_runtimetest_init_with_value(_wi_runtimetest_t *, wi_uinteger_t);
static void								_wi_runtimetest_dealloc(wi_runtime_instance_t *);
static wi_runtime_instance_t *			_wi_runtimetest_copy(wi_runtime_instance_t *);
static wi_boolean_t						_wi_runtimetest_is_equal(wi_runtime_instance_t *, wi_runtime_instance_t *);
static wi_hash_code_t					_wi_runtimetest_hash(wi_runtime_instance_t *);
static wi_string_t *					_wi_runtimetest_description(wi_runtime_instance_t *);

static void								_wi_runtimetest_thread(wi_runtime_instance_t *);
static void								_wi_runtimetest_dictionary_thread(wi_runtime_instance_t *);

static _Atomic wi_uinteger_t			_wi_runtimetest_deallocs;
static _wi_runtimetest_t				*_wi_runtimetest_autorelease;

static wi_runtime_id_t					_wi_runtimetest_runtime_id = WI_RUNTIME_ID_NULL;
static wi_runtime_class_t				_wi_runtimetest_runtime_class = {
	"_wi_runtimetest_t",
	_wi_runtimetest_dealloc,
	_wi_runtimetest_copy,
	_wi_runtimetest_is_equal,
	_wi_runtimetest_description,
	_wi_runtimetest_hash
};



void wi_test_runtime_initialize(void) {
	_wi_runtimetest_runtime_id = wi_runtime_register_class(&_wi_runtimetest_runtime_class);
}



#pragma mark -

static _wi_runtimetest_t * _wi_runtimetest_alloc(void) {
	return wi_runtime_create_instance_with_options(_wi_runtimetest_runtime_id, sizeof(_wi_runtimetest_t), WI_RUNTIME_OPTION_IMMUTABLE);
}



static _wi_runtimetest_t * _wi_runtimetest_init_with_value(_wi_runtimetest_t *runtimetest, wi_uinteger_t value) {
	runtimetest->value = value;
	
	return runtimetest;
}



static void _wi_runtimetest_dealloc(wi_runtime_instance_t *instance) {
	_wi_runtimetest_t	*runtimetest = instance;
	
	if(runtimetest->sets_error)
		wi_error_set_errno(EINVAL);
	
	wi_autorelease(_wi_runtimetest_autorelease);
	_wi_runtimetest_autorelease = NULL;
	
	_wi_runtimetest_deallocs++;
}



static wi_runtime_instance_t * _wi_runtimetest_copy(wi_runtime_instance_t *instance) {
	_wi_runtimetest_t	*runtimetest = instance;
	
	return _wi_runtimetest_init_with_value(_wi_runtimetest_alloc(), runtimetest->value);
}



static wi_boolean_t _wi_runtimetest_is_equal(wi_runtime_instance_t *instance1, wi_runtime_instance_t *instance2) {
	_wi_runtimetest_t	*runtimetest1 = instance1;
	_wi_runtimetest_t	*runtimetest2 = instance2;
	
	return (runtimetest1->value == runtimetest2->value);
}



static wi_hash_code_t _wi_runtimetest_hash(wi_runtime_instance_t *instance) {
	_wi_runtimetest_t	*runtimetest = instance;
	
	return runtimetest->value;
}



static wi_string_t * _wi_runtimetest_description(wi_runtime_instance_t *instance) {
	_wi_runtimetest_t	*runtimetest = instance;
	
	return wi_string_with_format(WI_STR("value=%lu"), runtimetest->value);
}



#pragma mark -

void wi_test_runtime_info(void) {
	_wi_runtimetest_t		*runtimetest;
	
	WI_TEST_ASSERT_EQUALS(wi_runtime_class_with_name(WI_STR("_wi_runtimetest_t")), &_wi_runtimetest_runtime_class, "");
	WI_TEST_ASSERT_EQUALS(wi_runtime_class_with_id(_wi_runtimetest_runtime_id), &_wi_runtimetest_runtime_class, "");
	
	runtimetest = _wi_runtimetest_init_with_value(_wi_runtimetest_alloc(), 42);
	
	WI_TEST_ASSERT_EQUALS(wi_runtime_id(runtimetest), _wi_runtimetest_runtime_id, "");
	WI_TEST_ASSERT_EQUALS(wi_runtime_class(runtimetest), &_wi_runtimetest_runtime_class, "");
	WI_TEST_ASSERT_EQUAL_INSTANCES(wi_runtime_class_name(runtimetest), wi_string_with_cstring(_wi_runtimetest_runtime_class.name), "");
	
	wi_release(runtimetest);
}



void wi_test_runtime_functions(void) {
	_wi_runtimetest_t			*runtimetest1, *runtimetest2;
	_wi_mutable_runtimetest_t	*runtimetest3;
	
	_wi_runtimetest_deallocs = 0;
	
	runtimetest1 = _wi_runtimetest_init_with_value(_wi_runtimetest_alloc(), 42);
	runtimetest2 = wi_copy(runtimetest1);
	
	WI_TEST_ASSERT_TRUE(runtimetest1 == runtimetest2, "");
	
	wi_release(runtimetest2);

	runtimetest3 = wi_mutable_copy(runtimetest1);
	
	WI_TEST_ASSERT_TRUE(runtimetest1 != runtimetest3, "");
	WI_TEST_ASSERT_EQUALS(runtimetest1->value, runtimetest3->value, "");
	WI_TEST_ASSERT_TRUE(wi_is_equal(runtimetest1, runtimetest3), "");
	
	runtimetest3->value++;
	
	WI_TEST_ASSERT_FALSE(wi_is_equal(runtimetest1, runtimetest3), "");
	
	wi_release(runtimetest3);
	
	WI_TEST_ASSERT_EQUALS(_wi_runtimetest_deallocs, 1U, "");
	WI_TEST_ASSERT_EQUAL_INSTANCES(wi_description(runtimetest1), WI_STR("value=42"), "");
	WI_TEST_ASSERT_EQUALS(wi_hash(runtimetest1), 42U, "");
	
	wi_release(runtimetest1);
}



void wi_test_runtime_pool(void) {
	wi_pool_t			*pool, *pool2;
	_wi_runtimetest_t	*runtimetest, *runtimetest2;
	
	_wi_runtimetest_deallocs = 0;
	
	pool = wi_pool_init(wi_pool_alloc());
	runtimetest = wi_retain(wi_autorelease(_wi_runtimetest_init_with_value(_wi_runtimetest_alloc(), 42)));
	wi_release(pool);
	WI_TEST_ASSERT_EQUALS(wi_retain_count(runtimetest), 1U, "");
	wi_release(runtimetest);

	pool = wi_pool_init(wi_pool_alloc());
	runtimetest = wi_retain(wi_autorelease(_wi_runtimetest_init_with_value(_wi_runtimetest_alloc(), 42)));
	wi_pool_drain(pool);
	WI_TEST_ASSERT_EQUALS(wi_retain_count(runtimetest), 1U, "");
	wi_release(pool);
	wi_release(runtimetest);
	
	pool = wi_pool_init(wi_pool_alloc());
	runtimetest = wi_retain(wi_autorelease(_wi_runtimetest_init_with_value(_wi_runtimetest_alloc(), 42)));
	pool2 = wi_pool_init(wi_pool_alloc());
	runtimetest2 = wi_retain(wi_autorelease(_wi_runtimetest_init_with_value(_wi_runtimetest_alloc(), 42)));
	wi_release(pool2);
	WI_TEST_ASSERT_EQUALS(wi_retain_count(runtimetest2), 1U, "");
	wi_release(pool);
	WI_TEST_ASSERT_EQUALS(wi_retain_count(runtimetest), 1U, "");
	wi_release(runtimetest);
	wi_release(runtimetest2);
}



void wi_test_runtime_retain(void) {
	_wi_runtimetest_t		*runtimetest, *runtimetest2;
	
	_wi_runtimetest_deallocs = 0;

	runtimetest = _wi_runtimetest_init_with_value(_wi_runtimetest_alloc(), 42);
	
	WI_TEST_ASSERT_EQUALS(wi_retain_count(runtimetest), 1U, "");
	
	runtimetest2 = wi_retain(runtimetest);
	
	WI_TEST_ASSERT_EQUALS(wi_retain_count(runtimetest), 2U, "");
	WI_TEST_ASSERT_EQUALS(runtimetest, runtimetest2, "");
	
	wi_release(runtimetest);
	
	WI_TEST_ASSERT_EQUALS(wi_retain_count(runtimetest), 1U, "");
	
	wi_release(runtimetest);
	
	WI_TEST_ASSERT_EQUALS(_wi_runtimetest_deallocs, 1U, "");
}



void wi_test_runtime_retain_many(void) {
	_wi_runtimetest_t		*runtimetest;
	wi_uinteger_t			i;
	
	_wi_runtimetest_deallocs = 0;
	
	runtimetest = _wi_runtimetest_init_with_value(_wi_runtimetest_alloc(), 42);
	
	for(i = 0; i < 70000; i++)
		wi_retain(runtimetest);
	
	WI_TEST_ASSERT_EQUALS(wi_retain_count(runtimetest), 70001U, "");
	
	for(i = 0; i < 70000; i++)
		wi_release(runtimetest);
	
	WI_TEST_ASSERT_EQUALS(_wi_runtimetest_deallocs, 0U, "");
	
	wi_release(runtimetest);
	
	WI_TEST_ASSERT_EQUALS(_wi_runtimetest_deallocs, 1U, "");
}



void wi_test_runtime_pool_autorelease_in_dealloc(void) {
	wi_pool_t		*pool;
	
	_wi_runtimetest_deallocs = 0;
	
	pool = wi_pool_init(wi_pool_alloc());
	_wi_runtimetest_autorelease = _wi_runtimetest_init_with_value(_wi_runtimetest_alloc(), 1);
	wi_autorelease(_wi_runtimetest_init_with_value(_wi_runtimetest_alloc(), 2));
	wi_release(pool);
	
	WI_TEST_ASSERT_EQUALS(_wi_runtimetest_deallocs, 2U, "");
}



void wi_test_runtime_thread_argument(void) {
#ifdef WI_PTHREADS
	_wi_runtimetest_t		*runtimetest;
	wi_uinteger_t			i;
	
	_wi_runtimetest_deallocs = 0;
	_wi_runtimetest_autorelease = _wi_runtimetest_init_with_value(_wi_runtimetest_alloc(), 1);
	
	/* the thread holds the last reference to its argument, and deallocating it autoreleases */
	runtimetest = _wi_runtimetest_init_with_value(_wi_runtimetest_alloc(), 2);
	WI_TEST_ASSERT_TRUE(wi_thread_create_thread(_wi_runtimetest_thread, runtimetest), "%m");
	wi_release(runtimetest);
	
	for(i = 0; i < 500 && _wi_runtimetest_deallocs < 2; i++)
		wi_thread_sleep(0.01);
	
	WI_TEST_ASSERT_EQUALS(_wi_runtimetest_deallocs, 2U, "");
#endif
}



void wi_test_runtime_thread_dictionary(void) {
#ifdef WI_PTHREADS
	wi_uinteger_t			i;
	
	_wi_runtimetest_deallocs = 0;
	
	WI_TEST_ASSERT_TRUE(wi_thread_create_thread(_wi_runtimetest_dictionary_thread, NULL), "%m");
	
	for(i = 0; i < 500 && _wi_runtimetest_deallocs < 20; i++)
		wi_thread_sleep(0.01);
	
	WI_TEST_ASSERT_EQUALS(_wi_runtimetest_deallocs, 20U, "");
#endif
}



/* leaves objects in the dictionary that set an error when they are deallocated, whatever the order is */
static void _wi_runtimetest_dictionary_thread(wi_runtime_instance_t *argument) {
	wi_pool_t				*pool;
	_wi_runtimetest_t		*runtimetest;
	wi_uinteger_t			i;
	
	pool = wi_pool_init(wi_pool_alloc());
	
	for(i = 0; i < 20; i++) {
		runtimetest = _wi_runtimetest_init_with_value(_wi_runtimetest_alloc(), i);
		runtimetest->sets_error = true;
		wi_mutable_dictionary_set_data_for_key(wi_thread_dictionary(), runtimetest, wi_string_with_format(WI_STR("key %lu"), i));
		wi_release(runtimetest);
	}
	
	wi_release(pool);
}



static void _wi_runtimetest_thread(wi_runtime_instance_t *argument) {
	wi_thread_sleep(0.05);
}



void wi_test_runtime_hash(void) {
	/* numbers that are equal have to have the same hash, whatever they are stored as */
	WI_TEST_ASSERT_EQUALS(wi_hash(wi_number_with_int32(INT32_MIN)), wi_hash(wi_number_with_int64(INT32_MIN)), "");
	WI_TEST_ASSERT_EQUALS(wi_hash(wi_number_with_int32(-5)), wi_hash(wi_number_with_double(-5.0)), "");
	WI_TEST_ASSERT_EQUALS(wi_hash(wi_number_with_double(HUGE_VAL)), wi_hash(wi_number_with_double(HUGE_VAL)), "");
	WI_TEST_ASSERT_TRUE(wi_hash(wi_number_with_double(-1.25)) != wi_hash(wi_number_with_double(-1.0)), "");
	WI_TEST_ASSERT_TRUE(wi_hash(WI_STR("\177\177\177\177")) != wi_hash(WI_STR("\377\377\377\377")), "");
}



void wi_test_runtime_backtrace(void) {
	wi_array_t		*array;
	
	array = wi_backtrace();
	
	WI_TEST_ASSERT_TRUE(!array || wi_array_count(array) > 0, "");
}
