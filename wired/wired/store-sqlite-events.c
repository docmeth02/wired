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

#include <time.h>
#include <wired/wired.h>

#include "store.h"
#include "store-sqlite.h"

/* The part of the store for what somebody did to the server or to others */


#define WD_STORE_EVENT_COLUMNS \
	"number, time, event, sender, nick, login, member, user, user_nick, ip, subject, board, path, target, dropbox, old, new, text, " \
	"amount, flag, last, shortened"


static void								wd_store_event_dealloc(wi_runtime_instance_t *);

static wi_array_t *						wd_store_read_events(const char *, const char *, ...);
static wi_boolean_t						wd_store_insert_event(wd_store_event_t *);
static wi_boolean_t						wd_store_make_room_for_events(wd_store_event_t *);


static wi_runtime_id_t					wd_store_event_runtime_id = WI_RUNTIME_ID_NULL;
static wi_runtime_class_t				wd_store_event_runtime_class = {
	"wd_store_event_t",
	wd_store_event_dealloc,
	NULL,
	NULL,
	NULL,
	NULL
};


void wd_store_events_init(void) {
	wd_store_event_runtime_id = wi_runtime_register_class(&wd_store_event_runtime_class);
}



wd_store_event_t * wd_store_event(void) {
	return wi_autorelease(wi_runtime_create_instance(wd_store_event_runtime_id, sizeof(wd_store_event_t)));
}



static void wd_store_event_dealloc(wi_runtime_instance_t *instance) {
	wd_store_event_t	*event = instance;
	
	wi_release(event->event);
	wi_release(event->sender);
	wi_release(event->nick);
	wi_release(event->login);
	wi_release(event->user);
	wi_release(event->user_nick);
	wi_release(event->ip);
	wi_release(event->subject);
	wi_release(event->path);
	wi_release(event->target);
	wi_release(event->old_value);
	wi_release(event->new_value);
	wi_release(event->text);
}



#pragma mark -

/* Events of the given kinds, which are part of the statement, and done by or to the account with this login. All if they are
   NULL. The first ones after a number, or the last ones before another, ascending. NULL if it fails. */
wi_array_t * wd_store_events(uint64_t after, uint64_t before, wi_uinteger_t limit, wi_boolean_t from_start, wi_string_t *kinds, wi_string_t *login) {
	wi_array_t		*events = NULL;
	wi_string_t		*sql;
	
	sql = wi_string_with_format(WI_STR("SELECT " WD_STORE_EVENT_COLUMNS " FROM events WHERE number > ? AND number < ? "
									   "AND (?3 IS NULL OR login = ?3 OR user = ?3) %@ ORDER BY number %s LIMIT ?4"),
		kinds ? wi_string_with_format(WI_STR("AND event IN (%@)"), kinds) : WI_STR(""),
		from_start ? "" : "DESC");
	
	wi_lock_lock(wd_store_lock);
	
	if(wd_store_connect())
		events = wd_store_read_events(wi_string_cstring(sql), "nnsn", (int64_t) after, (int64_t) before, login, (int64_t) limit);
	
	wi_lock_unlock(wd_store_lock);
	
	return events;
}



static wi_array_t * wd_store_read_events(const char *sql, const char *types, ...) {
	wi_mutable_array_t	*events;
	wd_store_event_t	*event;
	sqlite3_stmt		*statement;
	va_list				ap;
	int					result;
	
	va_start(ap, types);
	result = wd_store_prepare(&statement, sql, types, ap);
	va_end(ap);
	
	events = wi_mutable_array();
	
	if(result == SQLITE_OK)
		result = sqlite3_step(statement);
	
	for(; result == SQLITE_ROW; result = sqlite3_step(statement)) {
		event				= wd_store_event();
		event->number		= sqlite3_column_int64(statement, 0);
		event->time			= sqlite3_column_int64(statement, 1);
		event->event		= wi_retain(wd_store_string_in_column(statement, 2));
		event->sender		= wi_retain(wd_store_string_in_column(statement, 3));
		event->nick			= wi_retain(wd_store_string_in_column(statement, 4));
		event->login		= wi_retain(wd_store_string_in_column(statement, 5));
		event->is_member	= (sqlite3_column_int(statement, 6) != 0);
		event->user			= wi_retain(wd_store_string_in_column(statement, 7));
		event->user_nick	= wi_retain(wd_store_string_in_column(statement, 8));
		event->ip			= wi_retain(wd_store_string_in_column(statement, 9));
		event->subject		= wi_retain(wd_store_string_in_column(statement, 10));
		event->board		= sqlite3_column_int64(statement, 11);
		event->path			= wi_retain(wd_store_string_in_column(statement, 12));
		event->target		= wi_retain(wd_store_string_in_column(statement, 13));
		event->dropboxes	= sqlite3_column_int(statement, 14);
		event->old_value	= wi_retain(wd_store_string_in_column(statement, 15));
		event->new_value	= wi_retain(wd_store_string_in_column(statement, 16));
		event->text			= wi_retain(wd_store_string_in_column(statement, 17));
		event->amount		= sqlite3_column_int64(statement, 18);
		event->flag			= (sqlite3_column_int(statement, 19) != 0);
		event->last			= sqlite3_column_int64(statement, 20);
		event->shortened	= sqlite3_column_int(statement, 21);
		
		wi_mutable_array_add_data(events, event);
	}
	
	sqlite3_finalize(statement);
	
	if(result != SQLITE_DONE) {
		wd_store_fail();
		
		return NULL;
	}
	
	return events;
}



/* If the same sender has an event of this kind that is not older than the interval in seconds, that one counts this as well.
   0 for a new one in any case. */
wi_boolean_t wd_store_add_event(wd_store_event_t *event, int64_t interval) {
	int64_t			number = 0;
	wi_boolean_t	result;
	
	wi_lock_lock(wd_store_lock);
	
	result = wd_store_begin(WD_STORE_FAST);
	
	if(result) {
		if(interval > 0) {
			result = wd_store_read_number(&number, "SELECT IFNULL(MAX(number), 0) FROM events WHERE sender = ? AND event = ? AND time > ?", "ssn",
				event->sender, event->event, event->time - interval);
		}
		
		if(number > 0) {
			result = (wd_store_execute(NULL, "UPDATE events SET amount = amount + 1, last = ?, user = IFNULL(?, user) WHERE number = ?", "nsn",
				event->time, event->user, number) == SQLITE_DONE);
		} else {
			result = (result && wd_store_insert_event(event) && wd_store_make_room_for_events(event));
		}
		
		result = wd_store_end(result);
	}
	
	wi_lock_unlock(wd_store_lock);
	
	return result;
}



static wi_boolean_t wd_store_insert_event(wd_store_event_t *event) {
	return (wd_store_execute(NULL,
		"INSERT INTO events (time, event, sender, nick, login, member, user, user_nick, ip, subject, board, path, target, dropbox, old, new, text, "
		"amount, flag, last, shortened) VALUES (?, ?, ?, ?, ?, CASE WHEN ?3 IS NULL THEN NULL ELSE ? END, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)", "nssssnssssnssnsssnnnn",
		event->time, event->event, event->sender, event->nick, event->login, (int64_t) event->is_member, event->user, event->user_nick, event->ip,
		event->subject, (int64_t) event->board, event->path, event->target, (int64_t) event->dropboxes, event->old_value, event->new_value, event->text,
		(int64_t) event->amount, (int64_t) event->flag, event->last, (int64_t) event->shortened) == SQLITE_DONE);
}



/* Whoever causes many events pushes the own ones out first, and of these the kind that there is most of. Nothing that is done
   without an account of a member can push out what members did. */
static wi_boolean_t wd_store_make_room_for_events(wd_store_event_t *event) {
	int64_t			count = 0, outside_count = 0, max;
	wi_boolean_t	is_outside, result = true;
	
	is_outside	= (event->sender && !event->is_member);
	max			= is_outside ? WD_STORE_MAX_OUTSIDE_EVENTS : WD_STORE_MAX_EVENTS;
	
	if(event->sender) {
		result = wd_store_read_number(&count, "SELECT COUNT(*) FROM events WHERE sender = ?", "s", event->sender);
		
		if(result && count > max / WD_STORE_EVENT_SHARES) {
			result = (wd_store_execute(NULL,
				"DELETE FROM events WHERE number = (SELECT MIN(number) FROM events WHERE sender = ?1 AND event = "
				"(SELECT event FROM events WHERE sender = ?1 GROUP BY event ORDER BY COUNT(*) DESC, event LIMIT 1))", "s",
				event->sender) == SQLITE_DONE);
			wd_store_has_remains = true;
		}
	}
	
	if(result)
		result = wd_store_read_number(&outside_count, "SELECT COUNT(*) FROM events WHERE member = 0", "");
	
	/* faster than counting the others */
	if(result && !is_outside)
		result = wd_store_read_number(&count, "SELECT COUNT(*) FROM events", "");
	
	count = is_outside ? outside_count : count - outside_count;
	
	if(result && count > max) {
		result = (wd_store_execute(NULL, is_outside ?
			"DELETE FROM events WHERE number IN (SELECT number FROM events WHERE member = 0 ORDER BY number LIMIT ?)" :
			"DELETE FROM events WHERE number IN (SELECT number FROM events WHERE member IS NOT 0 ORDER BY number LIMIT ?)",
			"n", count - max) == SQLITE_DONE);
		wd_store_has_remains = true;
	}
	
	return result;
}



/* Deletes those that are older */
wi_boolean_t wd_store_expire_events(int64_t time) {
	int64_t			count;
	wi_boolean_t	result;
	
	do {
		wi_lock_lock(wd_store_lock);
		
		count	= 0;
		result	= (wd_store_connect() &&
				   (wd_store_read_number(&count, "SELECT COUNT(*) FROM (SELECT number FROM events WHERE time < ? LIMIT ?)", "nn",
						time, (int64_t) WD_STORE_EXPIRE_COUNT) || wd_store_fail()));
		
		if(result && count > 0) {
			result = (wd_store_begin(WD_STORE_FAST) &&
					  wd_store_end(wd_store_execute(NULL, "DELETE FROM events WHERE number IN (SELECT number FROM events WHERE time < ? LIMIT ?)", "nn",
						time, (int64_t) WD_STORE_EXPIRE_COUNT) == SQLITE_DONE));
			wd_store_has_remains = true;
		}
		
		wi_lock_unlock(wd_store_lock);
	} while(result && count == WD_STORE_EXPIRE_COUNT);
	
	return result;
}
