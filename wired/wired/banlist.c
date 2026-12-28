/* $Id$ */

/*
 *  Copyright (c) 2003-2007 Axel Andersson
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

#include "config.h"

#include <wired/wired.h>

#include "accounts.h"
#include "banlist.h"
#include "connections.h"
#include "events.h"
#include "server.h"
#include "settings.h"
#include "storage.h"
#include "store.h"
#include "text.h"

#define WD_BANLIST_TIMER_INTERVAL		60.0

/* bytes */
#define WD_BANLIST_REASON_LIMIT			1000


static void								wd_banlist_update_with_timer(wi_timer_t *);
static wi_boolean_t						wd_banlist_load(void);
static void								wd_banlist_store(wd_store_ban_t *);
static void								wd_banlist_begin_ban(wd_store_ban_t *);
static wi_boolean_t						wd_banlist_ban_has_ended(wd_store_ban_t *);
static int64_t							wd_banlist_end_of_ban(wd_store_ban_t *);
static wd_store_ban_t *					wd_banlist_ban_with_number(uint64_t);
static void								wd_banlist_remove_expired_bans(void);
static wi_array_t *						wd_banlist_bans(void);
static wi_integer_t						wd_banlist_compare_bans(wi_runtime_instance_t *, wi_runtime_instance_t *);


/* The bans that end by themselves, by wd_connections_client_for_ip(). They count from the moment when they are in here, whether
   the store works or not. */
static wi_mutable_dictionary_t			*wd_banlist_bans_by_client;

/* Held while bans change, here and in the store. Nobody who only looks for one waits for the store. */
static wi_lock_t						*wd_banlist_lock;

/* whether those of the store are in here */
static _Atomic wi_boolean_t				wd_banlist_is_loaded;

static uint64_t							wd_banlist_last_number;
static wi_timer_t						*wd_banlist_timer;


void wd_banlist_init(void) {
	wd_banlist_bans_by_client	= wi_dictionary_init(wi_mutable_dictionary_alloc());
	wd_banlist_lock				= wi_lock_init(wi_lock_alloc());
	wd_banlist_timer			= wi_timer_init_with_function(wi_timer_alloc(),
															  wd_banlist_update_with_timer,
															  WD_BANLIST_TIMER_INTERVAL,
															  true);
}



void wd_banlist_schedule(void) {
	wi_timer_schedule(wd_banlist_timer);
}



static void wd_banlist_update_with_timer(wi_timer_t *timer) {
	wd_banlist_update();
}



/* At the start, before anybody can connect, and then regularly: the store can work later, or again. Until it does, everybody
   who connects causes another attempt, as nobody knows who is banned. */
void wd_banlist_update(void) {
	wi_enumerator_t		*enumerator;
	wd_store_ban_t		*ban;
	
	wi_lock_lock(wd_banlist_lock);
	
	if(wd_banlist_load()) {
		wd_banlist_remove_expired_bans();
		
		enumerator = wi_array_data_enumerator(wd_banlist_bans());
		
		while((ban = wi_enumerator_next_data(enumerator))) {
			if(!ban->is_stored)
				wd_banlist_store(ban);
		}
	}
	
	wi_lock_unlock(wd_banlist_lock);
}



/* Those that were added before are newer */
static wi_boolean_t wd_banlist_load(void) {
	wi_enumerator_t		*enumerator;
	wi_array_t			*bans;
	wd_store_ban_t		*ban, *newer_ban;
	
	if(wd_banlist_is_loaded)
		return true;
	
	bans = wd_store_bans();
	
	if(!bans)
		return false;
	
	enumerator = wi_array_data_enumerator(bans);
	
	wi_dictionary_wrlock(wd_banlist_bans_by_client);
	
	while((ban = wi_enumerator_next_data(enumerator))) {
		wd_banlist_begin_ban(ban);
		ban->is_stored = ban->has_row = true;
		newer_ban = wi_dictionary_data_for_key(wd_banlist_bans_by_client, ban->client);
		
		if(newer_ban)
			newer_ban->has_row = true;
		else
			wi_mutable_dictionary_set_data_for_key(wd_banlist_bans_by_client, ban, ban->client);
		
		wd_banlist_last_number = WI_MAX(wd_banlist_last_number, ban->number);
	}
	
	wi_dictionary_unlock(wd_banlist_bans_by_client);
	
	wd_banlist_is_loaded = true;
	
	return true;
}



static void wd_banlist_store(wd_store_ban_t *ban) {
	if(wd_store_add_ban(ban))
		ban->is_stored = ban->has_row = true;
}



/* From here on, its time runs with a clock that nobody can set. If the other one was set back since, the ban does not get longer
   than it was. */
static void wd_banlist_begin_ban(wd_store_ban_t *ban) {
	ban->monotonic_end = wi_monotonic_time_interval() + WI_MIN(ban->end - wi_time_interval(), (wi_time_interval_t) (ban->end - ban->time));
}



static wi_boolean_t wd_banlist_ban_has_ended(wd_store_ban_t *ban) {
	return (ban->monotonic_end <= wi_monotonic_time_interval());
}



/* As the clock is set now. Rounded, as both clocks are not read at exactly the same time. */
static int64_t wd_banlist_end_of_ban(wd_store_ban_t *ban) {
	return (int64_t) (wi_time_interval() + ban->monotonic_end - wi_monotonic_time_interval() + 0.5);
}



#pragma mark -

wi_boolean_t wd_banlist_ip_is_banned(wi_string_t *ip) {
	wi_file_t			*file;
	wi_string_t			*string;
	wd_store_ban_t		*ban;
	wi_boolean_t		banned = false;
	
	if(!wd_banlist_is_loaded)
		wd_banlist_update();
	
	wi_dictionary_rdlock(wd_banlist_bans_by_client);
	ban = wi_dictionary_data_for_key(wd_banlist_bans_by_client, wd_connections_client_for_ip(ip));
	banned = (ban && !wd_banlist_ban_has_ended(ban));
	wi_dictionary_unlock(wd_banlist_bans_by_client);
	
	if(banned)
		return banned;

	if(wd_settings->banlist) {
		file = wd_storage_open_list(wd_settings->banlist);
		
		if(file) {
			while((string = wi_file_read_config_line(file))) {
				if(wi_ip_matches_string(ip, string)) {
					banned = true;
					
					break;
				}
			}
		}
	}
	
	return banned;
}



/* The first user bans the second one */
void wd_banlist_ban_user(wd_user_t *user, wd_user_t *other_user, wi_string_t *reason) {
	wd_store_ban_t			*ban, *old_ban;
	wd_store_event_t		*event;
	wi_time_interval_t		interval;
	
	ban				= wd_store_ban();
	ban->client		= wi_retain(wd_connections_client_for_ip(wd_user_ip(other_user)));
	ban->user		= wi_retain(wd_text_line(wd_user_login(other_user), WD_TEXT_NAME_LIMIT));
	ban->user_nick	= wi_retain(wd_text_line(wd_user_nick(other_user), WD_TEXT_NAME_LIMIT));
	ban->is_member	= wd_user_is_member(other_user);
	ban->login		= wi_retain(wd_text_line(wd_user_login(user), WD_TEXT_NAME_LIMIT));
	ban->nick		= wi_retain(wd_text_line(wd_user_nick(user), WD_TEXT_NAME_LIMIT));
	ban->reason		= wi_retain(wd_text_by_cutting(wd_text_lines(reason), WD_BANLIST_REASON_LIMIT));
	
	wi_lock_lock(wd_banlist_lock);
	
	/* only now, as waiting for the store can take a while */
	interval		= wi_time_interval();
	ban->time		= interval;
	ban->end		= interval + WI_MIN(wd_settings->bantime, UINT32_MAX);
	
	/* never the same again, also after a restart */
	wd_banlist_last_number	= WI_MAX(wd_banlist_last_number + 1, (uint64_t) (interval * 1000.0));
	ban->number				= wd_banlist_last_number;
	
	wd_banlist_remove_expired_bans();
	wd_banlist_begin_ban(ban);
	
	wi_dictionary_wrlock(wd_banlist_bans_by_client);
	
	old_ban = wi_dictionary_data_for_key(wd_banlist_bans_by_client, ban->client);
	
	if(old_ban)
		ban->has_row = old_ban->has_row;
	
	wi_mutable_dictionary_set_data_for_key(wd_banlist_bans_by_client, ban, ban->client);
	wi_dictionary_unlock(wd_banlist_bans_by_client);
	
	wd_banlist_store(ban);
	
	wi_lock_unlock(wd_banlist_lock);
	
	event		= wd_events_event("user-banned", user);
	event->last	= ban->end;
	wd_events_set_user(event, ban->user, ban->user_nick);
	wd_events_set_ip(event, ban->client);
	wd_events_set_text(event, ban->reason);
	wd_events_add(event);
}



uint32_t wd_banlist_reply(void) {
	wi_enumerator_t		*enumerator;
	wd_user_t			*user = wd_users_user_for_thread();
	wd_account_t		*account = wd_user_account(user);
	wd_store_ban_t		*ban;
	wd_message_t		*message;
	wi_array_t			*bans;
	int64_t				end;
	
	if(!account->ban_users)
		return 516;
	
	wi_lock_lock(wd_banlist_lock);
	wd_banlist_remove_expired_bans();
	bans = wd_banlist_bans();
	wi_lock_unlock(wd_banlist_lock);
	
	enumerator = wi_array_data_enumerator(bans);
	
	while((ban = wi_enumerator_next_data(enumerator))) {
		end		= wd_banlist_end_of_ban(ban);
		message	= wd_message_with_number(662);
		wd_message_add_field(message, WI_STR("%llu"), ban->number);
		wd_message_add_string(message, wi_time_interval_rfc3339_string(end - (ban->end - ban->time)));
		wd_message_add_string(message, wi_time_interval_rfc3339_string(end));
		wd_message_add_attribute(message, WD_FEATURE_MONITOR, WI_STR("user=%@"), ban->user);
		wd_message_add_attribute(message, WD_FEATURE_MONITOR, WI_STR("user-nick=%@"), ban->user_nick);
		wd_message_add_attribute(message, WD_FEATURE_MONITOR, WI_STR("member=%u"), ban->is_member);
		wd_message_add_attribute(message, WD_FEATURE_MONITOR, WI_STR("nick=%@"), ban->nick);
		wd_message_add_attribute(message, WD_FEATURE_MONITOR, WI_STR("login=%@"), ban->login);
		wd_message_add_attribute(message, WD_FEATURE_MONITOR, WI_STR("reason=%@"), ban->reason);
		
		if(account->get_user_info)
			wd_message_add_attribute(message, WD_FEATURE_MONITOR, WI_STR("ip=%@"), ban->client);
		
		wd_reply_message(message);
	}
	
	return 0;
}



/* One that is stored would be there again after a restart, so it stays if it can't be deleted */
uint32_t wd_banlist_lift_ban(uint64_t number) {
	wd_user_t			*user = wd_users_user_for_thread();
	wd_store_ban_t		*ban;
	wd_store_event_t	*event;
	uint32_t			code = 0;
	
	if(!wd_user_account(user)->ban_users)
		return 516;
	
	wi_lock_lock(wd_banlist_lock);
	
	wd_banlist_remove_expired_bans();
	ban = wd_banlist_ban_with_number(number);
	
	if(!ban) {
		code = 540;
	}
	else if(ban->has_row && wd_store_delete_ban(ban->client) == WD_STORE_FAILED) {
		code = 500;
	} else {
		wi_dictionary_wrlock(wd_banlist_bans_by_client);
		wi_mutable_dictionary_remove_data_for_key(wd_banlist_bans_by_client, ban->client);
		wi_dictionary_unlock(wd_banlist_bans_by_client);
	}
	
	wi_lock_unlock(wd_banlist_lock);
	
	if(code == 0) {
		wi_log_info(WI_STR("%@ lifted the ban of \"%@\" for %@"),
			wd_user_identifier(user), ban->user, ban->client);
		
		event = wd_events_event("ban-lifted", user);
		wd_events_set_user(event, ban->user, ban->user_nick);
		wd_events_set_ip(event, ban->client);
		wd_events_add(event);
	}
	
	return code;
}



#pragma mark -

/* These need the lock */
static wd_store_ban_t * wd_banlist_ban_with_number(uint64_t number) {
	wi_enumerator_t		*enumerator;
	wd_store_ban_t		*ban;
	
	enumerator = wi_array_data_enumerator(wd_banlist_bans());
	
	while((ban = wi_enumerator_next_data(enumerator))) {
		if(ban->number == number)
			return ban;
	}
	
	return NULL;
}



/* Those that have not ended, sorted by their numbers */
static wi_array_t * wd_banlist_bans(void) {
	wi_enumerator_t		*enumerator;
	wi_mutable_array_t	*bans;
	wd_store_ban_t		*ban;
	
	bans		= wi_mutable_array();
	enumerator	= wi_array_data_enumerator(wi_dictionary_all_values(wd_banlist_bans_by_client));
	
	while((ban = wi_enumerator_next_data(enumerator))) {
		if(!wd_banlist_ban_has_ended(ban))
			wi_mutable_array_add_data(bans, ban);
	}
	
	wi_mutable_array_sort(bans, wd_banlist_compare_bans);
	
	return bans;
}



static wi_integer_t wd_banlist_compare_bans(wi_runtime_instance_t *instance1, wi_runtime_instance_t *instance2) {
	wd_store_ban_t	*ban1 = instance1, *ban2 = instance2;
	
	return (ban1->number < ban2->number) ? -1 : (ban1->number > ban2->number);
}



/* One that is stored stays until it can be deleted there */
static void wd_banlist_remove_expired_bans(void) {
	wi_enumerator_t		*enumerator;
	wd_store_ban_t		*ban;
	
	enumerator = wi_array_data_enumerator(wi_dictionary_all_values(wd_banlist_bans_by_client));
	
	while((ban = wi_enumerator_next_data(enumerator))) {
		if(wd_banlist_ban_has_ended(ban) && (!ban->has_row || wd_store_delete_ban(ban->client) != WD_STORE_FAILED)) {
			wi_dictionary_wrlock(wd_banlist_bans_by_client);
			wi_mutable_dictionary_remove_data_for_key(wd_banlist_bans_by_client, ban->client);
			wi_dictionary_unlock(wd_banlist_bans_by_client);
		}
	}
}
