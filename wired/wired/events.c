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

#include <stdatomic.h>
#include <string.h>
#include <time.h>
#include <wired/wired.h>

#include "accounts.h"
#include "boards.h"
#include "commands.h"
#include "connections.h"
#include "events.h"
#include "files.h"
#include "rights.h"
#include "server.h"
#include "settings.h"
#include "store.h"
#include "text.h"

#define WD_EVENTS_TIMER_INTERVAL			60.0

/* seconds in which the failed logins from an address are one event */
#define WD_EVENTS_LOGIN_INTERVAL			600

/* events that are read at once while searching */
#define WD_EVENTS_READ_COUNT				500

/* what was in a drop box at that time */
#define WD_EVENTS_PATH						(1 << 0)
#define WD_EVENTS_TARGET					(1 << 1)

/* which values are only the beginning */
#define WD_EVENTS_OLD_VALUE					(1 << 0)
#define WD_EVENTS_NEW_VALUE					(1 << 1)


/* An event, and which attributes the columns are that mean different things */
struct _wd_event_kind {
	const char								*name;
	const char								*group;
	
	const char								*subject;
	const char								*text;
	const char								*amount;
	const char								*flag;
	const char								*last;
};
typedef struct _wd_event_kind				wd_event_kind_t;

/* An attribute that is a text, so that a search can find it */
struct _wd_event_texts {
	wd_message_t							*message;
	wi_string_t								*search;
	wi_boolean_t							found;
};
typedef struct _wd_event_texts				wd_event_texts_t;


static void									wd_events_update_with_timer(wi_timer_t *);

static void									wd_events_set(wi_string_t **, wi_string_t *);
static void									wd_events_store(wd_store_event_t *, int64_t);

static const wd_event_kind_t *				wd_events_kind(wi_string_t *);
static wi_string_t *						wd_events_kinds_in_group(wi_string_t *);
static wi_boolean_t							wd_event_can_match(wd_store_event_t *, wi_string_t *);
static wd_message_t *						wd_event_message(wd_store_event_t *, wd_user_t *, wi_string_t *, wi_string_t *);
static void									wd_event_add_text(wd_event_texts_t *, const char *, wi_string_t *);
static wi_boolean_t							wd_events_user_can_read_board(wd_user_t *, uint64_t);
static wi_string_t *						wd_events_visible_path(wd_user_t *, wi_string_t *, wi_boolean_t);


static const wd_event_kind_t				wd_event_kinds[] = {
	{ "login-failed",			"logins",		.amount = "count", .last = "last" },
	{ "user-kicked",			"moderation",	.text = "reason" },
	{ "user-banned",			"moderation",	.text = "reason", .last = "until" },
	{ "ban-lifted",				"moderation" },
	{ "entry-deleted",			"moderation",	.subject = "name" },
	{ "news-cleared",			"moderation" },
	{ "user-created",			"accounts" },
	{ "user-changed",			"accounts",		.text = "changes" },
	{ "user-deleted",			"accounts",		.flag = "entries" },
	{ "user-registered",		"accounts",		.amount = "code" },
	{ "group-created",			"accounts",		.subject = "group" },
	{ "group-changed",			"accounts",		.subject = "group", .text = "changes" },
	{ "group-deleted",			"accounts",		.subject = "group" },
	{ "application-approved",	"accounts" },
	{ "application-refused",	"accounts" },
	{ "code-created",			"accounts",		.amount = "code" },
	{ "code-deleted",			"accounts",		.amount = "code" },
	{ "board-created",			"boards",		.subject = "name" },
	{ "board-changed",			"boards",		.subject = "name" },
	{ "board-deleted",			"boards",		.subject = "name" },
	{ "folder-created",			"files" },
	{ "file-changed",			"files" },
	{ "file-moved",				"files" },
	{ "file-deleted",			"files" },
	{ "file-uploaded",			"files",		.amount = "size", .flag = "complete" },
	{ "setting-changed",		"settings",		.subject = "setting" }
};

/* seconds, 0 if nothing is recorded, or -1 without a limit */
static _Atomic int64_t						wd_events_time;

static wi_timer_t							*wd_events_timer;

/* those that could not be stored since the last one that could */
static _Atomic wi_uinteger_t				wd_events_missing;


void wd_events_init(void) {
	wd_events_timer = wi_timer_init_with_function(wi_timer_alloc(),
												  wd_events_update_with_timer,
												  WD_EVENTS_TIMER_INTERVAL,
												  true);
}



void wd_events_schedule(void) {
	wi_timer_schedule(wd_events_timer);
}



void wd_events_apply_settings(void) {
	int64_t		time;
	
	if(!wd_text_parse_hours(wd_settings->eventstime, &time))
		wi_log_warn(WI_STR("The setting \"events time\" must be a number of hours or \"" WD_TEXT_UNLIMITED "\", events are not recorded"));
	
	wd_events_time = time;
}



/* Deletes what is too old, and everything if nothing is recorded */
void wd_events_update(void) {
	int64_t		interval = wd_events_time;
	
	if(interval >= 0)
		wd_store_expire_events((interval > 0) ? time(NULL) - interval : INT64_MAX);
}



static void wd_events_update_with_timer(wi_timer_t *timer) {
	wd_events_update();
}



#pragma mark -

/* The user is NULL if nobody knows who it was. Of guests, whose account says little, the address is recorded as well. */
wd_store_event_t * wd_events_event(const char *name, wd_user_t *user) {
	wd_store_event_t	*event;
	wi_string_t			*client, *identity;
	
	event			= wd_store_event();
	event->event	= wi_retain(wi_string_with_cstring(name));
	event->time		= time(NULL);
	
	if(user) {
		client				= wd_connections_client_for_ip(wd_user_ip(user));
		identity			= wd_user_identity(user);
		event->is_member	= wd_user_is_member(user);
		event->nick			= wi_retain(wd_text_line(wd_user_nick(user), WD_TEXT_NAME_LIMIT));
		event->login		= wi_retain(wd_text_line(wd_user_login(user), WD_TEXT_NAME_LIMIT));
		event->sender		= wi_retain((event->is_member && identity) ? identity : client);
		
		if(!event->is_member)
			event->ip = wi_retain(client);
	}
	
	return event;
}



static void wd_events_set(wi_string_t **field, wi_string_t *string) {
	wi_retain(string);
	wi_release(*field);
	*field = string;
}



/* To whom it was done. The nick can be NULL. */
void wd_events_set_user(wd_store_event_t *event, wi_string_t *login, wi_string_t *nick) {
	wd_events_set(&event->user, wd_text_line(login, WD_TEXT_NAME_LIMIT));
	
	if(nick)
		wd_events_set(&event->user_nick, wd_text_line(nick, WD_TEXT_NAME_LIMIT));
}



void wd_events_set_ip(wd_store_event_t *event, wi_string_t *ip) {
	wd_events_set(&event->ip, wd_connections_client_for_ip(ip));
}



void wd_events_set_subject(wd_store_event_t *event, wi_string_t *subject) {
	wd_events_set(&event->subject, wd_text_line(subject, WD_TEXT_NAME_LIMIT));
}



void wd_events_set_text(wd_store_event_t *event, wi_string_t *text) {
	wd_events_set(&event->text, wd_text_by_cutting(wd_text_lines(text), WD_EVENTS_TEXT_LIMIT));
}



void wd_events_set_values(wd_store_event_t *event, wi_string_t *old_value, wi_string_t *new_value) {
	wd_events_set(&event->old_value, wd_text_by_cutting(old_value, WD_EVENTS_TEXT_LIMIT));
	wd_events_set(&event->new_value, wd_text_by_cutting(new_value, WD_EVENTS_TEXT_LIMIT));
	
	if(wi_string_length(old_value) > WD_EVENTS_TEXT_LIMIT)
		event->shortened |= WD_EVENTS_OLD_VALUE;
	
	if(wi_string_length(new_value) > WD_EVENTS_TEXT_LIMIT)
		event->shortened |= WD_EVENTS_NEW_VALUE;
}



/* As the user sees them, who can have another folder than those who read this. The target can be NULL. */
void wd_events_set_paths(wd_store_event_t *event, wd_user_t *user, wi_string_t *path, wi_string_t *target) {
	wd_account_t	*account = wd_user_account(user);
	
	wd_events_set(&event->path, wd_text_by_cutting(wd_files_server_path(account, path), WD_EVENTS_PATH_LIMIT));
	
	if(wd_files_path_of_user_is_dropbox(user, path))
		event->dropboxes |= WD_EVENTS_PATH;
	
	if(target) {
		wd_events_set(&event->target, wd_text_by_cutting(wd_files_server_path(account, target), WD_EVENTS_PATH_LIMIT));
		
		if(wd_files_path_of_user_is_dropbox(user, target))
			event->dropboxes |= WD_EVENTS_TARGET;
	}
}



void wd_events_add(wd_store_event_t *event) {
	if(wd_events_time != 0)
		wd_events_store(event, 0);
}



/* Nothing depends on whether this works, but the log says so once */
static void wd_events_store(wd_store_event_t *event, int64_t interval) {
	wi_uinteger_t	missing;
	
	if(wd_store_add_event(event, interval)) {
		missing = atomic_exchange(&wd_events_missing, 0);
		
		if(missing > 0)
			wi_log_warn(WI_STR("Events are recorded again, %lu could not be"), missing);
	}
	else if(atomic_fetch_add(&wd_events_missing, 1) == 0) {
		wi_log_error(WI_STR("Could not record the event \"%@\": This and the following ones are missing until the database works again"),
			event->event);
	}
}



/* The login is NULL if there is no such account. Then it is not recorded, as it could be a password in the wrong place. */
void wd_events_add_failed_login(wi_string_t *ip, wi_string_t *login) {
	wd_store_event_t	*event;
	
	if(wd_events_time == 0)
		return;
	
	event			= wd_events_event("login-failed", NULL);
	event->sender	= wi_retain(wd_connections_client_for_ip(ip));
	event->amount	= 1;
	event->last		= event->time;
	
	wd_events_set_ip(event, ip);
	
	if(login)
		wd_events_set_user(event, login, NULL);
	
	wd_events_store(event, WD_EVENTS_LOGIN_INTERVAL);
}



/* The code is 0 without one */
void wd_events_add_registration(wi_string_t *ip, wi_string_t *login, uint64_t code) {
	wd_store_event_t	*event = wd_events_event("user-registered", NULL);
	
	event->sender	= wi_retain(wd_connections_client_for_ip(ip));
	event->amount	= code;
	
	wd_events_set_ip(event, ip);
	wd_events_set_user(event, login, NULL);
	wd_events_add(event);
}



void wd_events_add_upload(wd_user_t *user, wi_string_t *path, wi_file_offset_t size, wi_boolean_t is_complete) {
	wd_store_event_t	*event = wd_events_event("file-uploaded", user);
	
	event->amount	= size;
	event->flag		= is_complete;
	
	wd_events_set_paths(event, user, path, NULL);
	wd_events_add(event);
}



/* The user of the thread did these. The board is 0 for the chat, whose entries have none. */
void wd_events_add_deleted_entry(wi_string_t *login, wi_string_t *nick, uint64_t board, wi_string_t *board_name) {
	wd_store_event_t	*event = wd_events_event("entry-deleted", wd_users_user_for_thread());
	
	wd_events_set_user(event, login, nick);
	
	if(board > 0) {
		event->board = board;
		wd_events_set_subject(event, board_name);
	}
	
	wd_events_add(event);
}



void wd_events_add_with_user(const char *name, wi_string_t *login) {
	wd_store_event_t	*event = wd_events_event(name, wd_users_user_for_thread());
	
	wd_events_set_user(event, login, NULL);
	wd_events_add(event);
}



void wd_events_add_with_subject(const char *name, wi_string_t *subject) {
	wd_store_event_t	*event = wd_events_event(name, wd_users_user_for_thread());
	
	wd_events_set_subject(event, subject);
	wd_events_add(event);
}



void wd_events_add_with_board(const char *name, uint64_t board, wi_string_t *board_name) {
	wd_store_event_t	*event = wd_events_event(name, wd_users_user_for_thread());
	
	event->board = board;
	wd_events_set_subject(event, board_name);
	wd_events_add(event);
}



void wd_events_add_with_code(const char *name, uint64_t number) {
	wd_store_event_t	*event = wd_events_event(name, wd_users_user_for_thread());
	
	event->amount = number;
	wd_events_add(event);
}



void wd_events_add_with_paths(const char *name, wi_string_t *path, wi_string_t *target) {
	wd_user_t			*user = wd_users_user_for_thread();
	wd_store_event_t	*event = wd_events_event(name, user);
	
	wd_events_set_paths(event, user, path, target);
	wd_events_add(event);
}



#pragma mark -

/* Returns 0 or the number of the error. The group, the login and what to search for can be NULL. */
uint32_t wd_events_reply(uint64_t after, uint64_t before, wi_uinteger_t limit, wi_boolean_t from_start, wi_string_t *group, wi_string_t *login, wi_string_t *search, wi_boolean_t *more) {
	wi_pool_t				*pool;
	wi_enumerator_t			*enumerator;
	wi_mutable_array_t		*messages;
	wi_array_t				*events;
	wi_string_t				*kinds = NULL;
	wd_user_t				*user = wd_users_user_for_thread();
	wd_store_event_t		*event;
	wd_message_t			*message;
	int64_t					interval = wd_events_time;
	wi_uinteger_t			i, count, read_count;
	
	*more = false;
	
	if(!(wd_user_rights(user) & WD_RIGHT_READ_EVENTS))
		return 516;
	
	if(group) {
		kinds = wd_events_kinds_in_group(group);
		
		if(!kinds)
			return 542;
	}
	
	messages	= wi_mutable_array();
	read_count	= search ? WD_EVENTS_READ_COUNT : limit + 1;
	
	/* what can't be found must not be told by the number of events, so they are counted after the search */
	do {
		pool	= wi_pool_init(wi_pool_alloc());
		events	= wd_store_events(after, before, read_count, from_start, kinds, login);
		
		if(!events) {
			wi_release(pool);
			
			return 500;
		}
		
		count		= wi_array_count(events);
		enumerator	= wi_array_data_enumerator(events);
		
		while(wi_array_count(messages) <= limit && (event = wi_enumerator_next_data(enumerator))) {
			if(from_start)
				after = event->number;
			else
				before = event->number;
			
			if(search && !wd_event_can_match(event, search))
				continue;
			
			message = wd_event_message(event, user, login, search);
			
			if(message)
				wi_mutable_array_add_data(messages, message);
		}
		
		wi_release(pool);
	} while(count == read_count && wi_array_count(messages) <= limit && wd_user_state(user) == WD_USER_LOGGED_IN);
	
	count = wi_array_count(messages);
	
	if(count > limit) {
		count = limit;
		*more = true;
	}
	
	for(i = 0; i < count; i++)
		wd_reply_message(WI_ARRAY(messages, from_start ? i : count - i - 1));
	
	if(interval >= 0)
		wd_message_add_attribute(wd_command_result(), WD_FEATURE_EVENTS, WI_STR("kept=%lld"), interval);
	
	return 0;
}



static const wd_event_kind_t * wd_events_kind(wi_string_t *name) {
	wi_uinteger_t		i;
	
	for(i = 0; i < WI_ARRAY_SIZE(wd_event_kinds); i++) {
		if(strcmp(wd_event_kinds[i].name, wi_string_cstring(name)) == 0)
			return &wd_event_kinds[i];
	}
	
	return NULL;
}



/* As a part of a statement, or NULL if there is no such group */
static wi_string_t * wd_events_kinds_in_group(wi_string_t *group) {
	wi_mutable_string_t		*kinds;
	wi_uinteger_t			i;
	
	kinds = wi_mutable_string();
	
	for(i = 0; i < WI_ARRAY_SIZE(wd_event_kinds); i++) {
		if(strcmp(wd_event_kinds[i].group, wi_string_cstring(group)) == 0)
			wi_mutable_string_append_format(kinds, WI_STR("%s'%s'"), (wi_string_length(kinds) > 0) ? "," : "", wd_event_kinds[i].name);
	}
	
	return (wi_string_length(kinds) > 0) ? kinds : NULL;
}



/* Whether any text of it matches, visible or not. This is much faster than finding out what is visible. */
static wi_boolean_t wd_event_can_match(wd_store_event_t *event, wi_string_t *search) {
	wi_string_t			*strings[] = { event->nick, event->login, event->user, event->user_nick, event->ip, event->subject, event->path, event->target,
									   event->old_value, event->new_value, event->text };
	wi_mutable_string_t	*string;
	wi_uinteger_t		i;
	
	string = wi_mutable_string();
	
	for(i = 0; i < WI_ARRAY_SIZE(strings); i++) {
		if(strings[i])
			wi_mutable_string_append_format(string, WI_STR("%@\n"), strings[i]);
	}
	
	return wd_files_name_matches_query(string, search, false);
}



/* With what the user can see otherwise as well. Returns NULL if it doesn't concern the login then, or none of these texts
   matches the search. */
static wd_message_t * wd_event_message(wd_store_event_t *event, wd_user_t *user, wi_string_t *login, wi_string_t *search) {
	wd_account_t				*account = wd_user_account(user);
	const wd_event_kind_t		*kind = wd_events_kind(event->event);
	wd_event_texts_t			texts;
	wd_message_t				*message;
	wi_string_t					*path = NULL, *target = NULL;
	wi_boolean_t				can_read_board, is_hidden;
	
	if(!kind)
		return NULL;
	
	if(event->path)
		path = wd_events_visible_path(user, event->path, (event->dropboxes & WD_EVENTS_PATH) != 0);
	
	if(event->target)
		target = wd_events_visible_path(user, event->target, (event->dropboxes & WD_EVENTS_TARGET) != 0);
	
	/* asked only once, because it can change at any time */
	can_read_board	= (event->board > 0 && wd_events_user_can_read_board(user, event->board));
	
	/* then nothing else is told about it either */
	is_hidden		= ((event->path && !path) || (event->board > 0 && !can_read_board));
	
	if(login && !wi_is_equal(event->login, login) && (is_hidden || !wi_is_equal(event->user, login)))
		return NULL;
	
	message = wd_message_with_number(670);
	wd_message_add_field(message, WI_STR("%llu"), event->number);
	wd_message_add_string(message, wi_time_interval_rfc3339_string(event->time));
	wd_message_add_string(message, event->event);
	
	texts.message	= message;
	texts.search	= search;
	texts.found		= false;
	
	if(event->login) {
		wd_event_add_text(&texts, "nick", event->nick);
		wd_event_add_text(&texts, "login", event->login);
		wd_message_add_attribute(message, WD_FEATURE_EVENTS, WI_STR("member=%u"), event->is_member);
	}
	
	if(!is_hidden) {
		wd_event_add_text(&texts, "user", event->user);
		wd_event_add_text(&texts, "user-nick", event->user_nick);
	}
	
	if(account->get_user_info)
		wd_event_add_text(&texts, "ip", event->ip);
	
	if(kind->subject && (strcmp(kind->subject, "name") != 0 || can_read_board))
		wd_event_add_text(&texts, kind->subject, event->subject);
	
	if(can_read_board)
		wd_message_add_attribute(message, WD_FEATURE_EVENTS, WI_STR("board=%llu"), event->board);
	
	if(kind->text && strcmp(kind->text, "changes") == 0)
		wd_message_add_attribute(message, WD_FEATURE_EVENTS, WI_STR("changes=%@"), event->text);
	else if(kind->text)
		wd_event_add_text(&texts, kind->text, event->text);
	
	/* of an invitation code, there can be none */
	if(kind->amount && !is_hidden && (event->amount > 0 || strcmp(kind->amount, "code") != 0))
		wd_message_add_attribute(message, WD_FEATURE_EVENTS, WI_STR("%s=%llu"), kind->amount, event->amount);
	
	if(kind->flag && !is_hidden)
		wd_message_add_attribute(message, WD_FEATURE_EVENTS, WI_STR("%s=%u"), kind->flag, event->flag);
	
	if(kind->last)
		wd_message_add_attribute(message, WD_FEATURE_EVENTS, WI_STR("%s=%@"), kind->last, wi_time_interval_rfc3339_string(event->last));
	
	wd_event_add_text(&texts, "path", path);
	wd_event_add_text(&texts, "to", target);
	
	if(wd_user_rights(user) & WD_RIGHT_CHANGE_SETTINGS) {
		wd_event_add_text(&texts, "old", event->old_value);
		wd_event_add_text(&texts, "new", event->new_value);
		
		if(event->shortened) {
			wd_message_add_attribute(message, WD_FEATURE_EVENTS, WI_STR("shortened=%s%s%s"),
				(event->shortened & WD_EVENTS_OLD_VALUE) ? "old" : "",
				(event->shortened == (WD_EVENTS_OLD_VALUE | WD_EVENTS_NEW_VALUE)) ? WD_GROUP_SEPARATOR_STR : "",
				(event->shortened & WD_EVENTS_NEW_VALUE) ? "new" : "");
		}
	}
	
	return (!search || texts.found) ? message : NULL;
}



/* NULL for one that is not there or not visible */
static void wd_event_add_text(wd_event_texts_t *texts, const char *name, wi_string_t *text) {
	if(!text)
		return;
	
	wd_message_add_attribute(texts->message, WD_FEATURE_EVENTS, WI_STR("%s=%@"), name, text);
	
	if(texts->search && !texts->found)
		texts->found = wd_files_name_matches_query(text, texts->search, false);
}



static wi_boolean_t wd_events_user_can_read_board(wd_user_t *user, uint64_t number) {
	wi_boolean_t	result;
	
	if(wd_user_rights(user) & WD_RIGHT_MANAGE_BOARDS)
		return true;
	
	wd_server_lock_publishing();
	result = wd_boards_user_can_read(user, number);
	wd_server_unlock_publishing();
	
	return result;
}



/* As the user would see it in a list, or NULL. Somebody can have made a folder a drop box later, or the other way round. */
static wi_string_t * wd_events_visible_path(wd_user_t *user, wi_string_t *path, wi_boolean_t was_in_dropbox) {
	wd_account_t	*account = wd_user_account(user);
	wi_string_t		*folder;
	
	if(account->files) {
		folder = wd_files_server_path(account, WI_STR("/"));
		
		if(!wi_is_equal(folder, WI_STR("/"))) {
			if(!wi_string_has_prefix(path, wi_string_with_format(WI_STR("%@/"), folder)))
				return NULL;
			
			path = wi_string_substring_from_index(path, wi_string_length(folder));
		}
	}
	
	if(!account->view_dropboxes && (was_in_dropbox || wd_files_path_is_dropbox(path)))
		return NULL;
	
	return wd_files_path_is_hidden(path) ? NULL : path;
}
