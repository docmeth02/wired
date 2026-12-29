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

#include "store.h"
#include "store-sqlite.h"

/* logins of the same user within this time are one */
#define WD_STORE_CONNECT_INTERVAL		600

/* more would only be good for those who fill the database */
#define WD_STORE_MAX_CONNECTS			10000

/* The part of the store for profiles and logins. A trigger deletes those of an account that is deleted. */


static void							wd_store_profile_dealloc(wi_runtime_instance_t *);
static void							wd_store_connect_dealloc(wi_runtime_instance_t *);
static wi_boolean_t					wd_store_add_connect(wd_store_connect_t *);
static wi_boolean_t					wd_store_set_profile_value(wi_string_t *, const char *, wi_string_t *);


static wi_runtime_id_t				wd_store_profile_runtime_id = WI_RUNTIME_ID_NULL;
static wi_runtime_class_t			wd_store_profile_runtime_class = {
	"wd_store_profile_t",
	wd_store_profile_dealloc,
	NULL,
	NULL,
	NULL,
	NULL
};

static wi_runtime_id_t				wd_store_connect_runtime_id = WI_RUNTIME_ID_NULL;
static wi_runtime_class_t			wd_store_connect_runtime_class = {
	"wd_store_connect_t",
	wd_store_connect_dealloc,
	NULL,
	NULL,
	NULL,
	NULL
};


void wd_store_profiles_init(void) {
	wd_store_profile_runtime_id = wi_runtime_register_class(&wd_store_profile_runtime_class);
	wd_store_connect_runtime_id = wi_runtime_register_class(&wd_store_connect_runtime_class);
}



#pragma mark -

static void wd_store_profile_dealloc(wi_runtime_instance_t *instance) {
	wd_store_profile_t		*profile = instance;
	
	wi_release(profile->text);
	wi_release(profile->style);
	wi_release(profile->image);
	wi_release(profile->links);
}



wd_store_connect_t * wd_store_connect_record(void) {
	return wi_autorelease(wi_runtime_create_instance(wd_store_connect_runtime_id, sizeof(wd_store_connect_t)));
}



static void wd_store_connect_dealloc(wi_runtime_instance_t *instance) {
	wd_store_connect_t		*connect = instance;
	
	wi_release(connect->nick);
	wi_release(connect->login);
	wi_release(connect->identity);
}



#pragma mark -

/* Sets the time of the login before, or 0. The login is only recorded for others if wanted, and if the account is not
   hidden. */
wi_boolean_t wd_store_begin_session(wd_store_connect_t *connect, wi_boolean_t record, uint64_t *last) {
	int64_t			time = 0, hidden = 0;
	wi_boolean_t	result;
	
	wi_lock_lock(wd_store_lock);
	
	result = wd_store_begin(WD_STORE_SAFE);
	
	if(result) {
		if(connect->identity) {
			result = (wd_store_read_number(&time, "SELECT COALESCE((SELECT login FROM accounts WHERE type = 1 AND identity = ?), 0)", "s", connect->identity) &&
					  wd_store_read_number(&hidden, "SELECT COALESCE((SELECT hidden FROM accounts WHERE type = 1 AND identity = ?), 0)", "s", connect->identity) &&
					  wd_store_execute(NULL, "UPDATE accounts SET login = ? WHERE type = 1 AND identity = ? AND deleted IS NULL", "ns",
									   (int64_t) connect->time, connect->identity) == SQLITE_DONE);
		}
		
		if(result && record && !hidden)
			result = wd_store_add_connect(connect);
		
		result = wd_store_end(result);
	}
	
	wi_lock_unlock(wd_store_lock);
	
	*last = result ? time : 0;
	
	return result;
}



/* The account may have been deleted since the login was checked. Guests are only told apart by what others see of them. */
static wi_boolean_t wd_store_add_connect(wd_store_connect_t *connect) {
	return (wd_store_execute(NULL,
				"DELETE FROM connects WHERE member = ?1 AND login = ?2 AND identity IS ?3 AND (member OR nick = ?4) AND time > ?5", "nsssn",
				(int64_t) connect->member, connect->login, connect->identity, connect->nick,
				(int64_t) connect->time - WD_STORE_CONNECT_INTERVAL) == SQLITE_DONE &&
			wd_store_execute(NULL,
				"INSERT INTO connects (time, nick, login, member, identity) SELECT ?1, ?2, ?3, ?4, ?5 "
				"WHERE NOT EXISTS (SELECT 1 FROM accounts WHERE type = 1 AND identity = ?5 AND deleted IS NOT NULL)", "nssns",
				(int64_t) connect->time, connect->nick, connect->login, (int64_t) connect->member, connect->identity) == SQLITE_DONE &&
			wd_store_execute(NULL,
				"DELETE FROM connects WHERE number <= (SELECT number FROM connects ORDER BY number DESC LIMIT 1 OFFSET ?)", "n",
				(int64_t) WD_STORE_MAX_CONNECTS) == SQLITE_DONE);
}



wi_boolean_t wd_store_end_session(wi_string_t *identity) {
	wi_boolean_t	result;
	
	wi_lock_lock(wd_store_lock);
	
	result = wd_store_begin(WD_STORE_FAST);
	
	if(result) {
		result = wd_store_end(wd_store_execute(NULL, "UPDATE accounts SET logout = ? WHERE type = 1 AND identity = ? AND deleted IS NULL", "ns",
											   (int64_t) time(NULL), identity) == SQLITE_DONE);
	}
	
	wi_lock_unlock(wd_store_lock);
	
	return result;
}



#pragma mark -

/* Either all changes are made, or none */
wd_store_result_t wd_store_change_profile(wi_string_t *identity, const wd_store_profile_changes_t *changes) {
	wi_boolean_t	result;
	int64_t			exists = 0;
	
	wi_lock_lock(wd_store_lock);
	
	result = wd_store_begin(WD_STORE_SAFE);
	
	if(result) {
		result = wd_store_read_number(&exists, "SELECT EXISTS (SELECT 1 FROM accounts WHERE type = 1 AND identity = ? AND deleted IS NULL)", "s",
									  identity);
		
		if(result && exists) {
			result = (wd_store_execute(NULL, "INSERT OR IGNORE INTO profiles (identity) VALUES (?)", "s", identity) == SQLITE_DONE &&
					  (!changes->text || (wd_store_set_profile_value(identity, "UPDATE profiles SET text = ? WHERE identity = ?", changes->text) &&
										  wd_store_set_profile_value(identity, "UPDATE profiles SET style = ? WHERE identity = ?", changes->style))) &&
					  (!changes->image || wd_store_set_profile_value(identity, "UPDATE profiles SET image = ? WHERE identity = ?", changes->image)) &&
					  (!changes->links || wd_store_set_profile_value(identity, "UPDATE profiles SET links = ? WHERE identity = ?", changes->links)));
			
			if(result && changes->hidden >= 0) {
				result = wd_store_execute(NULL, "UPDATE accounts SET hidden = ? WHERE type = 1 AND identity = ?", "ns",
										  (int64_t) changes->hidden, identity) == SQLITE_DONE;
			}
			
			if(result && changes->hidden > 0)
				result = wd_store_execute(NULL, "DELETE FROM connects WHERE identity = ?", "s", identity) == SQLITE_DONE;
		}
		
		result = wd_store_end(result);
	}
	
	wi_lock_unlock(wd_store_lock);
	
	return !result ? WD_STORE_FAILED : exists ? WD_STORE_DONE : WD_STORE_NOT_FOUND;
}



/* An empty value is none */
static wi_boolean_t wd_store_set_profile_value(wi_string_t *identity, const char *sql, wi_string_t *value) {
	return (wd_store_execute(NULL, sql, "ss", (value && wi_string_length(value) > 0) ? value : NULL, identity) == SQLITE_DONE);
}



/* That of an account that is so new that the store does not have it is empty. NULL if it fails. */
wd_store_profile_t * wd_store_profile(wi_string_t *identity) {
	wd_store_profile_t	*profile = NULL;
	sqlite3_stmt		*statement;
	int					result;
	
	wi_lock_lock(wd_store_lock);
	
	if(wd_store_connect()) {
		result = wd_store_query(&statement,
			"SELECT p.text, p.style, p.image, p.links, a.since, MAX(COALESCE(a.login, 0), COALESCE(a.logout, 0)), a.hidden "
			"FROM accounts a LEFT JOIN profiles p ON p.identity = a.identity WHERE a.type = 1 AND a.identity = ?", "s", identity);
		
		if(result == SQLITE_ROW || result == SQLITE_DONE)
			profile = wi_autorelease(wi_runtime_create_instance(wd_store_profile_runtime_id, sizeof(wd_store_profile_t)));
		
		if(result == SQLITE_ROW) {
			profile->text		= wi_retain(wd_store_string_in_column(statement, 0));
			profile->style		= wi_retain(wd_store_string_in_column(statement, 1));
			profile->image		= wi_retain(wd_store_string_in_column(statement, 2));
			profile->links		= wi_retain(wd_store_string_in_column(statement, 3));
			profile->since		= sqlite3_column_int64(statement, 4);
			profile->seen		= sqlite3_column_int64(statement, 5);
			profile->hidden		= sqlite3_column_int(statement, 6);
		}
		
		sqlite3_finalize(statement);
		
		if(!profile)
			wd_store_fail();
	}
	
	wi_lock_unlock(wd_store_lock);
	
	return profile;
}



#pragma mark -

/* The latest ones since the time, with the latest first, or NULL if it fails. Those of the hidden accounts are left out, whose
   identities, or logins as long as they have none, are lines with a line end before and after each. */
wi_array_t * wd_store_connects(int64_t time, wi_string_t *hidden, wi_uinteger_t limit) {
	wi_mutable_array_t		*connects = NULL;
	wd_store_connect_t		*connect;
	sqlite3_stmt			*statement;
	int						result;
	
	wi_lock_lock(wd_store_lock);
	
	if(wd_store_connect()) {
		connects = wi_mutable_array();
		result = wd_store_query(&statement,
			"SELECT time, nick, login, member FROM connects WHERE time >= ? AND instr(?, char(10) || COALESCE(identity, login) || char(10)) = 0 "
			"ORDER BY time DESC, number DESC LIMIT ?", "nsn", time, hidden, (int64_t) limit);
		
		for(; result == SQLITE_ROW; result = sqlite3_step(statement)) {
			connect				= wd_store_connect_record();
			connect->time		= sqlite3_column_int64(statement, 0);
			connect->nick		= wi_retain(wd_store_string_in_column(statement, 1));
			connect->login		= wi_retain(wd_store_string_in_column(statement, 2));
			connect->member		= (sqlite3_column_int(statement, 3) != 0);
			
			wi_mutable_array_add_data(connects, connect);
		}
		
		sqlite3_finalize(statement);
		
		if(result != SQLITE_DONE) {
			wd_store_fail();
			connects = NULL;
		}
	}
	
	wi_lock_unlock(wd_store_lock);
	
	return connects;
}



/* Deletes those before the time */
wi_boolean_t wd_store_expire_connects(int64_t time) {
	wi_boolean_t	result = false;
	int64_t			exists;
	
	wi_lock_lock(wd_store_lock);
	
	if(wd_store_connect() && wd_store_read_number(&exists, "SELECT EXISTS (SELECT 1 FROM connects WHERE time < ?)", "n", time)) {
		result = !exists;
		
		if(exists && wd_store_begin(WD_STORE_FAST))
			result = wd_store_end(wd_store_execute(NULL, "DELETE FROM connects WHERE time < ?", "n", time) == SQLITE_DONE);
	}
	
	wi_lock_unlock(wd_store_lock);
	
	return result;
}
