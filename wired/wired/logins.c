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

#include <wired/wired.h>

#include "connections.h"
#include "logins.h"
#include "passwords.h"

/* the first failures have no consequence, then the refusal gets longer with each one */
#define WD_LOGINS_FREE_FAILURES			5
#define WD_LOGINS_MIN_DELAY				5.0
#define WD_LOGINS_MAX_DELAY				900.0
#define WD_LOGINS_MEMORY				3600.0
#define WD_LOGINS_MAX_RECORDS			1000

/* passwords that are checked at the same time; each occupies a processor */
#define WD_LOGINS_MAX_CHECKS			2
#define WD_LOGINS_CHECK_TIMEOUT			15.0


struct _wd_login_failures {
	wi_runtime_base_t					base;
	
	wi_string_t							*client;
	wi_uinteger_t						count;
	wi_time_interval_t					last_time;
	wi_time_interval_t					refused_until;
};
typedef struct _wd_login_failures		wd_login_failures_t;

enum _wd_logins_checks_state {
	WD_LOGINS_CHECKS_AVAILABLE			= 0,
	WD_LOGINS_CHECKS_BUSY
};


static void								wd_login_failures_dealloc(wi_runtime_instance_t *);

static wd_login_failures_t *			wd_logins_create_failures(wi_string_t *);
static void								wd_logins_make_room(void);
static wi_boolean_t						wd_logins_begin_check(void);
static void								wd_logins_end_check(void);


static wi_mutable_dictionary_t			*wd_logins_failures;

static wi_condition_lock_t				*wd_logins_checks_lock;
static wi_uinteger_t					wd_logins_checks;

static wi_condition_lock_t				*wd_logins_new_password_lock;

static wi_runtime_id_t					wd_login_failures_runtime_id = WI_RUNTIME_ID_NULL;
static wi_runtime_class_t				wd_login_failures_runtime_class = {
	"wd_login_failures_t",
	wd_login_failures_dealloc,
	NULL,
	NULL,
	NULL,
	NULL
};


void wd_logins_init(void) {
	wd_login_failures_runtime_id = wi_runtime_register_class(&wd_login_failures_runtime_class);
	
	wd_logins_failures = wi_dictionary_init(wi_mutable_dictionary_alloc());
	wd_logins_checks_lock = wi_condition_lock_init_with_condition(wi_condition_lock_alloc(), WD_LOGINS_CHECKS_AVAILABLE);
	wd_logins_new_password_lock = wi_condition_lock_init_with_condition(wi_condition_lock_alloc(), WD_LOGINS_CHECKS_AVAILABLE);
}



#pragma mark -

wi_boolean_t wd_logins_ip_is_refused(wi_string_t *ip) {
	return (wd_logins_refusal_for_ip(ip) > 0);
}



/* The seconds until the address can try again, or 0 */
wi_uinteger_t wd_logins_refusal_for_ip(wi_string_t *ip) {
	wd_login_failures_t	*failures;
	wi_time_interval_t	interval = 0.0;
	
	wi_dictionary_rdlock(wd_logins_failures);
	failures = wi_dictionary_data_for_key(wd_logins_failures, wd_connections_client_for_ip(ip));
	
	if(failures)
		interval = failures->refused_until - wi_monotonic_time_interval();
	
	wi_dictionary_unlock(wd_logins_failures);
	
	return (interval > 0.0) ? (wi_uinteger_t) interval + 1 : 0;
}



/* A successful login does not erase failures: anyone could have one as guest between two guesses */
void wd_logins_add_failure_for_ip(wi_string_t *ip) {
	wd_login_failures_t	*failures;
	wi_string_t			*client;
	wi_time_interval_t	interval, delay = 0.0;
	wi_uinteger_t		i, free_failures;
	
	client = wd_connections_client_for_ip(ip);
	interval = wi_monotonic_time_interval();
	
	wi_dictionary_wrlock(wd_logins_failures);
	
	failures = wi_dictionary_data_for_key(wd_logins_failures, client);
	
	if(!failures)
		failures = wd_logins_create_failures(client);
	
	if(interval - failures->last_time > WD_LOGINS_MEMORY)
		failures->count = 0;
	
	failures->last_time = interval;
	failures->count++;
	
	/* So many addresses belong to someone who changes them to get more attempts. The right password always works at
	   the first one, so nobody is locked out. */
	free_failures = (wi_dictionary_count(wd_logins_failures) >= WD_LOGINS_MAX_RECORDS) ? 1 : WD_LOGINS_FREE_FAILURES;
	
	if(failures->count >= free_failures) {
		delay = WD_LOGINS_MIN_DELAY;
		
		for(i = free_failures; i < failures->count && delay < WD_LOGINS_MAX_DELAY; i++)
			delay *= 2.0;
		
		delay = WI_MIN(delay, WD_LOGINS_MAX_DELAY);
		failures->refused_until = interval + delay;
	}
	
	wi_dictionary_unlock(wd_logins_failures);
	
	if(delay > 0.0)
		wi_log_warn(WI_STR("Refusing logins from %@ for %.0f seconds after repeated failures"), ip, delay);
}



static wd_login_failures_t * wd_logins_create_failures(wi_string_t *client) {
	wd_login_failures_t	*failures;
	
	if(wi_dictionary_count(wd_logins_failures) >= WD_LOGINS_MAX_RECORDS)
		wd_logins_make_room();
	
	failures = wi_autorelease(wi_runtime_create_instance(wd_login_failures_runtime_id, sizeof(wd_login_failures_t)));
	failures->client = wi_retain(client);
	
	wi_mutable_dictionary_set_data_for_key(wd_logins_failures, failures, client);
	
	return failures;
}



/* Forgets a client that is not refused at the moment; otherwise failures from many addresses would lift refusals */
static void wd_logins_make_room(void) {
	wi_enumerator_t		*enumerator;
	wd_login_failures_t	*failures, *oldest = NULL;
	wi_time_interval_t	interval;
	wi_boolean_t		refused, oldest_refused = false;
	
	interval = wi_monotonic_time_interval();
	enumerator = wi_array_data_enumerator(wi_dictionary_all_values(wd_logins_failures));
	
	while((failures = wi_enumerator_next_data(enumerator))) {
		refused = (failures->refused_until > interval);
		
		if(!oldest || (oldest_refused && !refused) || (oldest_refused == refused && failures->last_time < oldest->last_time)) {
			oldest = failures;
			oldest_refused = refused;
		}
	}
	
	wi_mutable_dictionary_remove_data_for_key(wd_logins_failures, oldest->client);
}



static void wd_login_failures_dealloc(wi_runtime_instance_t *instance) {
	wd_login_failures_t		*failures = instance;
	
	wi_release(failures->client);
}



#pragma mark -

/* Pass no password for an unknown account. Takes some time, so don't call this with a lock held. */
wi_boolean_t wd_logins_check_password(wi_string_t *password, wi_string_t *token, wi_string_t *ip) {
	wi_boolean_t	result = false;
	
	if(!wd_logins_begin_check()) {
		wi_log_warn(WI_STR("Could not check a password for %@: Too many others are waiting"), ip);
		
		return false;
	}
	
	/* others from this address may have failed while this one waited */
	if(!wd_logins_ip_is_refused(ip)) {
		result = wd_password_matches_token(password, token);
		
		if(!result)
			wd_logins_add_failure_for_ip(ip);
	}
	
	wd_logins_end_check();
	
	return result;
}



static wi_boolean_t wd_logins_begin_check(void) {
	if(!wi_condition_lock_lock_when_condition(wd_logins_checks_lock, WD_LOGINS_CHECKS_AVAILABLE, WD_LOGINS_CHECK_TIMEOUT))
		return false;
	
	wd_logins_checks++;
	wi_condition_lock_unlock_with_condition(wd_logins_checks_lock,
		(wd_logins_checks < WD_LOGINS_MAX_CHECKS) ? WD_LOGINS_CHECKS_AVAILABLE : WD_LOGINS_CHECKS_BUSY);
	
	return true;
}



static void wd_logins_end_check(void) {
	wi_condition_lock_lock(wd_logins_checks_lock);
	wd_logins_checks--;
	wi_condition_lock_unlock_with_condition(wd_logins_checks_lock, WD_LOGINS_CHECKS_AVAILABLE);
}



#pragma mark -

/* For users who register or change their password, one after the other. That way they never occupy all places, and logins
   go on. Returns false if too many others are waiting. */
wi_boolean_t wd_logins_begin_new_password(void) {
	if(!wi_condition_lock_lock_when_condition(wd_logins_new_password_lock, WD_LOGINS_CHECKS_AVAILABLE, WD_LOGINS_CHECK_TIMEOUT))
		return false;
	
	wi_condition_lock_unlock_with_condition(wd_logins_new_password_lock, WD_LOGINS_CHECKS_BUSY);
	
	return true;
}



/* Returns NULL if too many others are waiting. Takes some time, too. */
wi_string_t * wd_logins_hash_new_password(wi_string_t *token) {
	wi_string_t		*password;
	
	if(!wd_logins_begin_check())
		return NULL;
	
	password = wd_password_with_token(token);
	
	wd_logins_end_check();
	
	return password;
}



void wd_logins_end_new_password(void) {
	wi_condition_lock_lock(wd_logins_new_password_lock);
	wi_condition_lock_unlock_with_condition(wd_logins_new_password_lock, WD_LOGINS_CHECKS_AVAILABLE);
}
