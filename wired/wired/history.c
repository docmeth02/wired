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

#include <time.h>
#include <wired/wired.h>

#include "chats.h"
#include "connections.h"
#include "events.h"
#include "history.h"
#include "messages.h"
#include "pages.h"
#include "reactions.h"
#include "pictures.h"
#include "rights.h"
#include "server.h"
#include "settings.h"
#include "store.h"
#include "text.h"
#include "users.h"

/* between checks for entries whose time has passed */
#define WD_HISTORY_TIMER_INTERVAL		60.0


static void								wd_history_update_with_timer(wi_timer_t *);
static wi_boolean_t						wd_history_restore_topic(void);

static void								wd_history_extend_session(wd_user_t *, wd_rights_t);
static uint64_t							wd_history_number_before_entries(wd_user_t *, uint64_t);
static uint32_t							wd_history_find_entry(uint64_t, wd_store_entry_t **);
static uint32_t							wd_history_find_present_entry(uint64_t, wd_store_entry_t **);
static wi_boolean_t						wd_history_entry_is_from_user(wd_store_entry_t *, wd_user_t *);
static uint32_t							wd_history_code_for_result(wd_store_result_t);
static wi_boolean_t						wd_history_is_current_topic(wd_store_entry_t *);
static wd_store_entry_t *				wd_history_empty_topic(wi_string_t *);
static wd_message_t *					wd_history_removal_message(uint64_t);
static wd_message_t *					wd_history_message(uint32_t, wd_store_entry_t *);
static wd_message_t *					wd_history_marker_message(wd_user_t *, uint64_t);


static wi_timer_t						*wd_history_timer;

/* whether the topic of the last run was looked for */
static wi_boolean_t						wd_history_topic_is_restored;


void wd_history_init(void) {
	wd_history_timer = wi_timer_init_with_function(wi_timer_alloc(),
												   wd_history_update_with_timer,
												   WD_HISTORY_TIMER_INTERVAL,
												   true);
}



void wd_history_schedule(void) {
	wi_timer_schedule(wd_history_timer);
}



void wd_history_apply_settings(void) {
	wd_store_set_history_limits(wd_history_time(), wd_settings->historysize);
}



static void wd_history_update_with_timer(wi_timer_t *timer) {
	wd_history_update();
}



/* Deletes what is too old or too much, also after the settings have changed */
void wd_history_update(void) {
	wd_store_expire_entries();
	wd_pages_update();
	wd_history_restore_topic();
}



/* At the start, or when the store works for the first time. Returns false until then. */
static wi_boolean_t wd_history_restore_topic(void) {
	wd_store_entry_t	*entry;
	wd_store_result_t	result;
	wi_boolean_t		is_restored;
	
	wd_server_lock_publishing();
	
	if(!wd_history_topic_is_restored) {
		entry = wd_store_topic(&result);
		
		if(result != WD_STORE_FAILED) {
			wd_history_topic_is_restored = true;
			
			if(entry && !wd_chat_topic(wd_public_chat))
				wd_chat_publish_topic(wd_public_chat, wd_topic_with_entry(entry));
		}
	}
	
	is_restored = wd_history_topic_is_restored;
	wd_server_unlock_publishing();
	
	return is_restored;
}



#pragma mark -

/* Seconds, or 0 if there is no history */
int64_t wd_history_time(void) {
	return (int64_t) wd_settings->historytime;
}



int64_t wd_history_edit_time(void) {
	return (wd_history_time() > 0) ? WD_HISTORY_EDIT_TIME : 0;
}



#pragma mark -

/* Decides which entries exist for the user. Must be called with the publishing lock held. */
void wd_history_begin_session(wd_user_t *user) {
	uint64_t		number;
	
	if(wd_user_features(user) & WD_FEATURE_ENTRIES) {
		/* sessions only have this feature if the store has worked before */
		wd_store_highest_number(&number);
		wd_user_set_first_entry(user, number + 1);
		wd_history_extend_session(user, wd_user_rights(user));
	}
}



/* The same after the account has changed. A right that is lost counts at the next login only. */
void wd_history_change_session(wd_user_t *user, wd_rights_t old_rights) {
	if(wd_user_features(user) & WD_FEATURE_ENTRIES)
		wd_history_extend_session(user, wd_user_rights(user) & ~old_rights);
}



/* Lets the user see what these rights allow in addition, or later if this can't be found out now */
static void wd_history_extend_session(wd_user_t *user, wd_rights_t rights) {
	uint64_t		number = 0;
	
	if(!(rights & (WD_RIGHT_READ_HISTORY | WD_RIGHT_READ_LATEST)))
		return;
	
	if(!(rights & WD_RIGHT_READ_HISTORY) && !wd_store_number_of_latest(WD_HISTORY_LATEST, &number)) {
		wd_user_set_lacks_latest_entries(user, true);
		
		return;
	}
	
	wd_user_set_lacks_latest_entries(user, false);
	
	if(number < wd_user_first_entry(user))
		wd_user_set_first_entry(user, number);
}



/* Must be called with the publishing lock held */
wi_boolean_t wd_history_user_can_read_entry(wd_user_t *user, uint64_t number) {
	if(wd_user_lacks_latest_entries(user))
		wd_history_extend_session(user, WD_RIGHT_READ_LATEST);
	
	return (number >= wd_user_first_entry(user));
}



/* This number, or the one before the first entry that exists for the user if it is higher */
static uint64_t wd_history_number_before_entries(wd_user_t *user, uint64_t number) {
	return wd_history_user_can_read_entry(user, number) ? number : wd_user_first_entry(user) - 1;
}



#pragma mark -

/* What the user of this thread says now, in the form in which it is stored and extended sessions get it */
wd_store_entry_t * wd_history_entry(wd_store_entry_type_t type, wi_string_t *text, wi_string_t *style) {
	wd_user_t			*user = wd_users_user_for_thread();
	wd_store_entry_t	*entry;
	
	entry				= wd_store_entry_with_type(type);
	entry->nick			= wi_retain(wd_text_line(wd_user_nick(user), WD_TEXT_NAME_LIMIT));
	entry->login		= wi_retain(wd_text_line(wd_user_login(user), WD_TEXT_NAME_LIMIT));
	entry->text			= wi_retain((type == WD_STORE_TOPIC) ? wd_text_line(text, WD_TEXT_LIMIT) : wd_text_lines(text));
	entry->style		= wi_retain(style);
	entry->member		= wd_user_is_member(user);
	entry->identity		= wi_retain(wd_user_identity(user));
	
	if(!entry->member || !entry->identity)
		entry->session = wi_retain(wd_user_session(user));
	
	if(type == WD_STORE_TOPIC)
		entry->address = wi_retain(wd_user_ip(user));
	else if(!entry->member)
		entry->address = wi_retain(wd_connections_client_for_ip(wd_user_ip(user)));
	
	return entry;
}



/* Finds one that exists for the user of this thread, whose account may just have been deleted. Must be called with the
   publishing lock held. */
static uint32_t wd_history_find_entry(uint64_t number, wd_store_entry_t **entry) {
	wd_user_t			*user = wd_users_user_for_thread();
	wd_store_result_t	result;
	
	if(wd_user_state(user) != WD_USER_LOGGED_IN)
		return 516;
	
	*entry = wd_store_entry(number, &result);
	
	if(result == WD_STORE_FAILED)
		return 500;
	
	if(!*entry || wd_history_time() == 0 || !wd_history_user_can_read_entry(user, number))
		return 540;
	
	return 0;
}



/* The same for one that can be changed, as a placeholder can only be answered */
static uint32_t wd_history_find_present_entry(uint64_t number, wd_store_entry_t **entry) {
	uint32_t		code;
	
	code = wd_history_find_entry(number, entry);
	
	return (code == 0 && (*entry)->deleted) ? 540 : code;
}



/* Whether the user of this thread can react to it. Must be called with the publishing lock held. */
uint32_t wd_history_check_entry(uint64_t number) {
	wd_store_entry_t	*entry;
	
	return wd_history_find_present_entry(number, &entry);
}



/* Whether the user of this thread can answer it. Must be called with the publishing lock held. */
uint32_t wd_history_check_reply(uint64_t number) {
	wd_store_entry_t	*entry;
	
	return wd_history_find_entry(number, &entry);
}



/* An account that many people share does not tell who has written it */
static wi_boolean_t wd_history_entry_is_from_user(wd_store_entry_t *entry, wd_user_t *user) {
	if(entry->session)
		return wi_is_equal(entry->session, wd_user_session(user));
	
	return (wd_user_is_member(user) && wi_is_equal(entry->identity, wd_user_identity(user)));
}



static uint32_t wd_history_code_for_result(wd_store_result_t result) {
	switch(result) {
		case WD_STORE_DONE:			return 0;
		case WD_STORE_NOT_FOUND:	return 540;
		case WD_STORE_NO_ROOM:		return 541;
		case WD_STORE_FAILED:		break;
	}
	
	return 500;
}



#pragma mark -

uint32_t wd_history_reply_entries(uint64_t after, uint64_t before, wi_uinteger_t limit, wi_boolean_t from_start, wi_boolean_t *more) {
	wd_user_t			*user = wd_users_user_for_thread();
	wi_enumerator_t		*enumerator;
	wi_array_t			*entries;
	wd_store_entry_t	*entry;
	wd_message_t		*message;
	
	wd_server_lock_publishing();
	after = wd_history_number_before_entries(user, after);
	wd_server_unlock_publishing();
	
	*more = false;
	
	if(wd_history_time() == 0)
		return wd_store_is_available() ? 0 : 500;
	
	entries = wd_store_entries(after, before, limit, from_start, more);
	
	if(!entries)
		return 500;
	
	enumerator = wi_array_data_enumerator(entries);
	
	while((entry = wi_enumerator_next_data(enumerator))) {
		message = wd_history_message(350, entry);
		
		if(!wd_reactions_add_to_message(message, entry->number))
			return 500;
		
		wd_reply_message(message);
	}
	
	return 0;
}



uint32_t wd_history_edit_entry(uint64_t number, wi_string_t *text, wi_string_t *style) {
	wd_user_t			*user = wd_users_user_for_thread();
	wi_array_t			*pictures;
	wd_store_entry_t	*entry;
	uint32_t			code;
	
	wd_server_lock_publishing();
	
	code = wd_history_find_present_entry(number, &entry);
	
	if(code == 0) {
		if(!wd_history_entry_is_from_user(entry, user) || entry->type == WD_STORE_TOPIC)
			code = 516;
		else if(time(NULL) - entry->time > wd_history_edit_time())
			code = 546;
		else
			code = wd_user_check_style(user, style, text);
	}
	
	if(code == 0) {
		pictures = wi_retain(wd_pictures_by_removing_deleted(entry->pictures));
		wi_release(entry->pictures);
		entry->pictures = pictures;
		
		/* only pictures can do without a text */
		if(wi_string_length(text) == 0 && !pictures)
			code = 542;
	}
	
	if(code == 0) {
		wi_release(entry->text);
		wi_release(entry->style);
		entry->text		= wi_retain(text);
		entry->style	= wi_retain(style);
		entry->edited	= time(NULL);
		
		code = wd_history_code_for_result(wd_store_edit_entry(entry));
	}
	
	if(code == 0)
		wd_publish_entry_message(wd_history_message(353, entry), WD_FEATURE_CHANGE, number);
	
	wd_server_unlock_publishing();
	
	return code;
}



uint32_t wd_history_delete_entry(uint64_t number) {
	wd_user_t			*user = wd_users_user_for_thread();
	wd_store_entry_t	*entry, *topic = NULL;
	wd_store_result_t	result;
	wi_array_t			*numbers = NULL;
	uint64_t			removed;
	wi_uinteger_t		i;
	uint32_t			code;
	
	wd_server_lock_publishing();
	
	code = wd_history_find_present_entry(number, &entry);
	
	if(code == 0 && !(wd_user_rights(user) & WD_RIGHT_MODERATE)) {
		if(!wd_history_entry_is_from_user(entry, user) || entry->type == WD_STORE_TOPIC)
			code = 516;
		else if(time(NULL) - entry->time > wd_history_edit_time())
			code = 546;
	}
	
	if(code == 0) {
		if(wd_history_is_current_topic(entry))
			topic = wd_history_entry(WD_STORE_TOPIC, WI_STR(""), NULL);
		
		numbers = wd_store_delete_entry(number, topic, &result);
		code = wd_history_code_for_result(result);
	}
	
	if(code == 0) {
		if(wi_array_count(numbers) == 0) {
			entry->deleted = true;
			wd_publish_entry_message(wd_history_message(353, entry), WD_FEATURE_CHANGE, number);
		}
		
		for(i = 0; i < wi_array_count(numbers); i++) {
			removed = wi_number_int64(WI_ARRAY(numbers, i));
			wd_publish_entry_message(wd_history_removal_message(removed), WD_FEATURE_CHANGE, removed);
		}
		
		if(topic)
			wd_chat_publish_topic(wd_public_chat, wd_topic_with_entry(topic));
	}
	
	wd_server_unlock_publishing();
	
	if(code == 0 && !wd_history_entry_is_from_user(entry, user))
		wd_events_add_deleted_entry(entry->login, entry->nick, 0, NULL);
	
	return code;
}



/* Must be called with the publishing lock held */
void wd_history_publish_out_of_date(wd_features_t feature) {
	wd_message_t	*message;
	
	message = wd_message_with_number(357);
	wd_message_add_string(message, WI_STR(WD_HISTORY_CHAT));
	wd_publish_entry_message(message, feature, 0);
}



/* A part at a time, and announced at once, as there can be very many. The public chat is then no longer among the boards that
   have to be announced, as 0. Returns false if there may be some left. */
wi_boolean_t wd_history_delete_entries_of_account(wi_string_t *identity, wi_mutable_array_t *reacted_boards) {
	wd_store_entry_t	*topic, *new_topic = NULL;
	wd_store_result_t	result;
	wi_boolean_t		deleted = false, is_stored;
	
	if(!wd_history_restore_topic())
		return false;
	
	wd_server_lock_publishing();
	
	topic		= wd_store_topic(&result);
	is_stored	= (result != WD_STORE_FAILED);
	
	/* before the first part, as an older topic would be the current one after a crash otherwise */
	if(topic && wi_is_equal(topic->identity, identity)) {
		new_topic = wd_history_empty_topic(identity);
		is_stored = (wd_store_add_entry(new_topic) == WD_STORE_DONE);
	}
	
	wd_server_unlock_publishing();
	
	if(!is_stored)
		return false;
	
	while(true) {
		wd_server_lock_publishing();
		result = wd_store_delete_entries_of_account(identity);
		wd_server_unlock_publishing();
		
		if(result != WD_STORE_DONE)
			break;
		
		deleted = true;
		wi_thread_sleep(WD_STORE_PAUSE);
	}
	
	wd_server_lock_publishing();
	
	if(deleted) {
		wd_history_publish_out_of_date(WD_FEATURE_CHANGE);
		wi_mutable_array_remove_data(reacted_boards, wi_number_with_int64(0));
	}
	
	/* somebody can have set another one meanwhile */
	if(new_topic && wd_history_is_current_topic(topic))
		wd_chat_publish_topic(wd_public_chat, wd_topic_with_entry(new_topic));
	
	wd_server_unlock_publishing();
	
	return (result == WD_STORE_NOT_FOUND);
}



#pragma mark -

uint32_t wd_history_set_marker(uint64_t number) {
	wi_enumerator_t		*enumerator;
	wd_user_t			*user = wd_users_user_for_thread(), *other_user;
	wd_message_t		*message;
	wi_string_t			*identity = wd_user_identity(user);
	wd_store_result_t	result;
	
	if(!wd_user_is_member(user))
		return 516;
	
	if(!identity)
		return 500;
	
	wd_server_lock_publishing();
	
	if(wd_user_state(user) != WD_USER_LOGGED_IN) {
		wd_server_unlock_publishing();
		
		return 516;
	}
	
	result = wd_store_set_marker(identity, WI_STR(WD_HISTORY_CHAT), &number);
	
	if(result == WD_STORE_DONE) {
		enumerator = wi_array_data_enumerator(wd_users_all_users());
		
		while((other_user = wi_enumerator_next_data(enumerator))) {
			if(other_user == user || wd_user_state(other_user) != WD_USER_LOGGED_IN ||
			   !(wd_user_features(other_user) & WD_FEATURE_ENTRIES) || !wd_user_is_member(other_user) || !wi_is_equal(wd_user_identity(other_user), identity))
				continue;
			
			message = wd_history_marker_message(other_user, number);
			
			if(message)
				wd_sreply_message(other_user, message);
		}
	}
	
	wd_server_unlock_publishing();
	
	return (result == WD_STORE_FAILED) ? 500 : 0;
}



uint32_t wd_history_reply_markers(void) {
	wd_user_t			*user = wd_users_user_for_thread();
	wd_message_t		*message = NULL;
	wi_string_t			*identity = wd_user_identity(user);
	uint64_t			number;
	wi_boolean_t		logged_in;
	
	if(!wd_user_is_member(user))
		return 516;
	
	if(!identity)
		return 500;
	
	wd_server_lock_publishing();
	
	/* otherwise the marker may just have been deleted with the account */
	logged_in = (wd_user_state(user) == WD_USER_LOGGED_IN);
	
	if(logged_in && wd_store_marker(identity, WI_STR(WD_HISTORY_CHAT), &number))
		message = wd_history_marker_message(user, number);
	
	/* so that it is up to date where it appears among the entries */
	if(message)
		wd_sreply_message(user, message);
	
	wd_server_unlock_publishing();
	
	if(!message)
		return logged_in ? 500 : 516;
	
	return 0;
}



#pragma mark -

static wi_boolean_t wd_history_is_current_topic(wd_store_entry_t *entry) {
	wd_topic_t		*topic = wd_chat_topic(wd_public_chat);
	
	return (topic && wd_topic_number(topic) == entry->number);
}



/* In place of one that this account has set. It must not belong to the account as well, even if this deletes itself. Without
   a user, it is the server that goes on with a deletion. */
static wd_store_entry_t * wd_history_empty_topic(wi_string_t *identity) {
	wd_user_t			*user = wd_users_user_for_thread();
	wd_store_entry_t	*entry;
	
	if(user) {
		entry = wd_history_entry(WD_STORE_TOPIC, WI_STR(""), NULL);
		
		if(wi_is_equal(entry->identity, identity)) {
			wi_release(entry->identity);
			wi_release(entry->session);
			entry->identity	= NULL;
			entry->session	= wi_retain(wd_user_session(user));
		}
	} else {
		entry			= wd_store_entry_with_type(WD_STORE_TOPIC);
		entry->nick		= wi_retain(wd_text_line(wd_settings->name, WD_TEXT_NAME_LIMIT));
		entry->login	= wi_retain(WI_STR(""));
		entry->text		= wi_retain(WI_STR(""));
		entry->address	= wi_retain(WI_STR("127.0.0.1"));
	}
	
	return entry;
}



static wd_message_t * wd_history_removal_message(uint64_t number) {
	wd_message_t	*message;
	
	message = wd_message_with_number(354);
	wd_message_add_string(message, WI_STR(WD_HISTORY_CHAT));
	wd_message_add_field(message, WI_STR("%llu"), number);
	
	return message;
}



/* Everybody gets the same, so the address and what belongs to the account stay here */
static wd_message_t * wd_history_message(uint32_t number, wd_store_entry_t *entry) {
	static const char	*types[] = { NULL, "say", "me", "topic" };
	wd_message_t		*message;
	
	message = wd_message_with_number(number);
	wd_message_add_string(message, WI_STR(WD_HISTORY_CHAT));
	wd_message_add_field(message, WI_STR("%llu"), entry->number);
	wd_message_add_field(message, WI_STR("%s"), types[entry->type]);
	wd_message_add_string(message, wi_time_interval_rfc3339_string(entry->time));
	
	if(entry->deleted) {
		wd_message_add_string(message, NULL);
		wd_message_add_string(message, NULL);
		wd_message_add_string(message, NULL);
		wd_message_add_attribute(message, WD_FEATURE_ENTRIES, WI_STR("deleted=1"));
	} else {
		wd_message_add_string(message, entry->nick);
		wd_message_add_string(message, entry->login);
		wd_message_add_string(message, entry->text);
		wd_message_add_style(message, entry->style);
		wd_pictures_add_to_message(message, entry->pictures);
		wd_message_add_attribute(message, WD_FEATURE_ENTRIES, WI_STR("member=%u"), entry->member);
		
		if(entry->edited > 0)
			wd_message_add_attribute(message, WD_FEATURE_ENTRIES, WI_STR("edited=%@"), wi_time_interval_rfc3339_string(entry->edited));
	}
	
	if(entry->reply > 0)
		wd_message_add_attribute(message, WD_FEATURE_REPLIES, WI_STR("reply=%llu"), entry->reply);
	
	return message;
}



/* The unread entries are those that exist for this user. Returns NULL if they can't be counted. Must be called with the
   publishing lock held. */
static wd_message_t * wd_history_marker_message(wd_user_t *user, uint64_t number) {
	wd_message_t	*message;
	uint64_t		count = 0;
	
	if(wd_history_time() > 0 &&
	   !wd_store_count_unread(wd_user_identity(user), wd_history_number_before_entries(user, number), &count))
		return NULL;
	
	message = wd_message_with_number(356);
	wd_message_add_string(message, WI_STR(WD_HISTORY_CHAT));
	wd_message_add_field(message, WI_STR("%llu"), number);
	wd_message_add_field(message, WI_STR("%llu"), count);
	
	return message;
}
