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

#include "ratelimits.h"
#include "users.h"

#define WD_RATELIMITS_MINUTE				60.0
#define WD_RATELIMITS_HOUR					3600.0
#define WD_RATELIMITS_DAY					86400.0

/* records, before those whose interval has passed are removed */
#define WD_RATELIMITS_MAX_RECORDS			1000


struct _wd_ratelimit_rule {
	/* commands in an interval */
	wi_uinteger_t						count;
	wi_time_interval_t					interval;
	
	/* whether it is for all users together */
	wi_boolean_t						shared;
};
typedef struct _wd_ratelimit_rule		wd_ratelimit_rule_t;

struct _wd_ratelimit_record {
	wi_runtime_base_t					base;
	
	wi_time_interval_t					end;
	wi_uinteger_t						count;
};
typedef struct _wd_ratelimit_record		wd_ratelimit_record_t;


static wi_boolean_t						wd_ratelimits_allow(wd_ratelimit_t, wd_user_t *, wi_uinteger_t, wi_boolean_t, wi_uinteger_t *);
static wd_ratelimit_record_t *			wd_ratelimits_create_record(wi_string_t *, wi_time_interval_t, wi_time_interval_t);


static const wd_ratelimit_rule_t		wd_ratelimits_rules[] = {
	[WD_RATELIMIT_ENTRIES]				= { 60,		WD_RATELIMITS_MINUTE,	false },
	[WD_RATELIMIT_CHANGES]				= { 30,		WD_RATELIMITS_MINUTE,	false },
	[WD_RATELIMIT_REACTIONS]			= { 30,		WD_RATELIMITS_MINUTE,	false },
	[WD_RATELIMIT_MARKERS]				= { 120,	WD_RATELIMITS_MINUTE,	false },
	[WD_RATELIMIT_REGISTRATIONS]		= { 3,		WD_RATELIMITS_HOUR,		false },
	[WD_RATELIMIT_ALL_REGISTRATIONS]	= { 30,		WD_RATELIMITS_HOUR,		true },
	[WD_RATELIMIT_PASSWORDS]			= { 3,		WD_RATELIMITS_HOUR,		false },
	[WD_RATELIMIT_CODES]				= { 100,	WD_RATELIMITS_DAY,		false },
	[WD_RATELIMIT_PAGES]				= { 3,		WD_RATELIMITS_HOUR,		false },
	[WD_RATELIMIT_WRITES]				= { 10,		WD_RATELIMITS_MINUTE,	false },
	[WD_RATELIMIT_ATTACHMENTS]			= { 10,		WD_RATELIMITS_MINUTE,	false },
	[WD_RATELIMIT_ATTACHED_SIZE]		= { 200000,	WD_RATELIMITS_DAY,		false },
	[WD_RATELIMIT_PICTURES]				= { 120,	WD_RATELIMITS_MINUTE,	false },
	[WD_RATELIMIT_ADMINISTRATION]		= { 120,	WD_RATELIMITS_MINUTE,	false },
	[WD_RATELIMIT_SETTINGS]				= { 6,		WD_RATELIMITS_MINUTE,	true }
};

static wi_mutable_dictionary_t			*wd_ratelimits_records;

static wi_runtime_id_t					wd_ratelimit_record_runtime_id = WI_RUNTIME_ID_NULL;
static wi_runtime_class_t				wd_ratelimit_record_runtime_class = {
	"wd_ratelimit_record_t",
	NULL,
	NULL,
	NULL,
	NULL,
	NULL
};


void wd_ratelimits_init(void) {
	wd_ratelimit_record_runtime_id = wi_runtime_register_class(&wd_ratelimit_record_runtime_class);
	
	wd_ratelimits_records = wi_dictionary_init(wi_mutable_dictionary_alloc());
}



/* Counts a command for the account, or for the address of a guest. Returns false if there were too many, and the seconds
   until the next one is allowed. */
wi_boolean_t wd_ratelimits_count(wd_ratelimit_t limit, wd_user_t *user, wi_uinteger_t *retry) {
	return wd_ratelimits_allow(limit, user, 1, true, retry);
}



/* The same for a command that counts as much as so many */
wi_boolean_t wd_ratelimits_count_amount(wd_ratelimit_t limit, wd_user_t *user, wi_uinteger_t amount, wi_uinteger_t *retry) {
	return wd_ratelimits_allow(limit, user, amount, true, retry);
}



/* The same without counting it, for a command that can still fail for another reason */
wi_boolean_t wd_ratelimits_check(wd_ratelimit_t limit, wd_user_t *user, wi_uinteger_t *retry) {
	return wd_ratelimits_allow(limit, user, 1, false, retry);
}



static wi_boolean_t wd_ratelimits_allow(wd_ratelimit_t limit, wd_user_t *user, wi_uinteger_t amount, wi_boolean_t count, wi_uinteger_t *retry) {
	const wd_ratelimit_rule_t	*rule = &wd_ratelimits_rules[limit];
	wd_ratelimit_record_t		*record;
	wi_string_t					*key;
	wi_time_interval_t			interval;
	wi_boolean_t				allowed;
	
	key			= wi_string_with_format(WI_STR("%u %@"), limit, rule->shared ? WI_STR("") : wd_user_sender(user));
	interval	= wi_monotonic_time_interval();
	
	wi_dictionary_wrlock(wd_ratelimits_records);
	
	record = wi_dictionary_data_for_key(wd_ratelimits_records, key);
	
	if(!record || interval >= record->end)
		record = wd_ratelimits_create_record(key, interval, interval + rule->interval);
	
	allowed = (amount <= rule->count && record->count <= rule->count - amount);
	
	if(!allowed)
		*retry = (wi_uinteger_t) (record->end - interval) + 1;
	else if(count)
		record->count += amount;
	
	wi_dictionary_unlock(wd_ratelimits_records);
	
	return allowed;
}



static wd_ratelimit_record_t * wd_ratelimits_create_record(wi_string_t *key, wi_time_interval_t start, wi_time_interval_t end) {
	wi_enumerator_t			*enumerator;
	wi_string_t				*other_key;
	wd_ratelimit_record_t	*record;
	
	if(wi_dictionary_count(wd_ratelimits_records) >= WD_RATELIMITS_MAX_RECORDS) {
		enumerator = wi_array_data_enumerator(wi_dictionary_all_keys(wd_ratelimits_records));
		
		while((other_key = wi_enumerator_next_data(enumerator))) {
			record = wi_dictionary_data_for_key(wd_ratelimits_records, other_key);
			
			if(start >= record->end)
				wi_mutable_dictionary_remove_data_for_key(wd_ratelimits_records, other_key);
		}
	}
	
	record			= wi_autorelease(wi_runtime_create_instance(wd_ratelimit_record_runtime_id, sizeof(wd_ratelimit_record_t)));
	record->end		= end;
	
	wi_mutable_dictionary_set_data_for_key(wd_ratelimits_records, record, key);
	
	return record;
}
