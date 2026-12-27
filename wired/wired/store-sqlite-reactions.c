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

#include <stdarg.h>
#include <wired/wired.h>

#include "store.h"
#include "store-sqlite.h"

/* The part of the store for reactions. Triggers delete those of an entry or an account that is deleted. */


static void							wd_store_reaction_dealloc(wi_runtime_instance_t *);
static wi_boolean_t					wd_store_add_reaction(wd_store_reaction_t *, wi_uinteger_t, wi_uinteger_t, wd_store_result_t *);
static wi_boolean_t					wd_store_remove_reaction(wd_store_reaction_t *, wd_store_result_t *);
static wi_array_t *					wd_store_read_reactions(const char *, const char *, ...);


static wi_runtime_id_t				wd_store_reaction_runtime_id = WI_RUNTIME_ID_NULL;
static wi_runtime_class_t			wd_store_reaction_runtime_class = {
	"wd_store_reaction_t",
	wd_store_reaction_dealloc,
	NULL,
	NULL,
	NULL,
	NULL
};


void wd_store_reactions_init(void) {
	wd_store_reaction_runtime_id = wi_runtime_register_class(&wd_store_reaction_runtime_class);
}



#pragma mark -

wd_store_reaction_t * wd_store_reaction(void) {
	return wi_autorelease(wi_runtime_create_instance(wd_store_reaction_runtime_id, sizeof(wd_store_reaction_t)));
}



static void wd_store_reaction_dealloc(wi_runtime_instance_t *instance) {
	wd_store_reaction_t		*reaction = instance;
	
	wi_release(reaction->emoji);
	wi_release(reaction->identity);
	wi_release(reaction->nick);
	wi_release(reaction->login);
}



/* Adds or removes it, and sets the number of users who have the same one afterwards. Nothing is found if it is like that
   already. There is no room for more different ones than the limit, or than that of the account. */
wd_store_result_t wd_store_change_reaction(wd_store_reaction_t *reaction, wi_boolean_t add, wi_uinteger_t limit, wi_uinteger_t account_limit) {
	wd_store_result_t	result = WD_STORE_FAILED, change;
	int64_t				count = 0;
	
	wi_lock_lock(wd_store_lock);
	
	if(wd_store_begin(WD_STORE_FAST)) {
		if(wd_store_end((add ? wd_store_add_reaction(reaction, limit, account_limit, &change) : wd_store_remove_reaction(reaction, &change)) &&
						wd_store_read_number(&count, "SELECT COUNT(*) FROM reactions WHERE entry = ? AND emoji = ?", "ns",
											 (int64_t) reaction->entry, reaction->emoji)))
			result = change;
	}
	
	wi_lock_unlock(wd_store_lock);
	
	reaction->count = count;
	
	return result;
}



/* The position of an emoji is the number of its first use, also if that is gone */
static wi_boolean_t wd_store_add_reaction(wd_store_reaction_t *reaction, wi_uinteger_t limit, wi_uinteger_t account_limit, wd_store_result_t *result) {
	int64_t		present, others, own;
	
	if(!wd_store_read_number(&present, "SELECT EXISTS (SELECT 1 FROM reactions WHERE entry = ? AND emoji = ?)", "ns",
							 (int64_t) reaction->entry, reaction->emoji) ||
	   !wd_store_read_number(&others, "SELECT COUNT(DISTINCT emoji) FROM reactions WHERE entry = ?", "n", (int64_t) reaction->entry) ||
	   !wd_store_read_number(&own, "SELECT COUNT(*) FROM reactions WHERE entry = ? AND identity = ? AND emoji != ?", "nss",
							 (int64_t) reaction->entry, reaction->identity, reaction->emoji))
		return false;
	
	if((!present && others >= (int64_t) limit) || own >= (int64_t) account_limit) {
		*result = WD_STORE_NO_ROOM;
		
		return true;
	}
	
	/* the account and the entry may have been deleted since they were looked at */
	if(wd_store_execute(NULL,
			"INSERT OR IGNORE INTO reactions (number, entry, emoji, position, identity, nick, login) "
			"SELECT n.number, ?1, ?2, COALESCE((SELECT position FROM reactions WHERE entry = ?1 AND emoji = ?2 LIMIT 1), n.number), ?3, ?4, ?5 "
			"FROM (SELECT COALESCE(MAX(number), 0) + 1 AS number FROM reactions) n "
			"WHERE NOT EXISTS (SELECT 1 FROM accounts WHERE type = 1 AND identity = ?3 AND deleted IS NOT NULL) AND "
			"(EXISTS (SELECT 1 FROM entries WHERE number = ?1 AND NOT deleted) OR EXISTS (SELECT 1 FROM posts WHERE number = ?1 AND NOT deleted))", "nssss",
			(int64_t) reaction->entry, reaction->emoji, reaction->identity, reaction->nick, reaction->login) != SQLITE_DONE)
		return false;
	
	*result = (sqlite3_changes(wd_store_database) > 0) ? WD_STORE_DONE : WD_STORE_NOT_FOUND;
	
	return true;
}



static wi_boolean_t wd_store_remove_reaction(wd_store_reaction_t *reaction, wd_store_result_t *result) {
	if(wd_store_execute(NULL, "DELETE FROM reactions WHERE entry = ? AND emoji = ? AND identity = ?", "nss",
						(int64_t) reaction->entry, reaction->emoji, reaction->identity) != SQLITE_DONE)
		return false;
	
	*result = (sqlite3_changes(wd_store_database) > 0) ? WD_STORE_DONE : WD_STORE_NOT_FOUND;
	
	return true;
}



/* All of an entry, or NULL if it fails. They are sorted by the first use of each emoji. */
wi_array_t * wd_store_reactions(uint64_t entry) {
	return wd_store_read_reactions(
		"SELECT entry, emoji, identity, nick, login, COUNT(*) OVER (PARTITION BY emoji) FROM reactions WHERE entry = ? ORDER BY position, number", "n",
		(int64_t) entry);
}



/* One for each emoji of an entry, with the identity only if the account is among those who have it. In the same order. */
wi_array_t * wd_store_reaction_counts(uint64_t entry, wi_string_t *identity) {
	return wd_store_read_reactions(
		"SELECT entry, emoji, MAX(CASE WHEN identity = ? THEN identity END), NULL, NULL, COUNT(*) FROM reactions WHERE entry = ? "
		"GROUP BY emoji ORDER BY position", "sn", identity, (int64_t) entry);
}



static wi_array_t * wd_store_read_reactions(const char *sql, const char *types, ...) {
	wi_mutable_array_t		*reactions = NULL;
	wd_store_reaction_t		*reaction;
	sqlite3_stmt			*statement;
	va_list					ap;
	int						result;
	
	wi_lock_lock(wd_store_lock);
	
	if(wd_store_connect()) {
		va_start(ap, types);
		result = wd_store_prepare(&statement, sql, types, ap);
		va_end(ap);
		
		if(result == SQLITE_OK) {
			reactions = wi_mutable_array();
			
			while((result = sqlite3_step(statement)) == SQLITE_ROW) {
				reaction			= wd_store_reaction();
				reaction->entry		= sqlite3_column_int64(statement, 0);
				reaction->emoji		= wi_retain(wd_store_string_in_column(statement, 1));
				reaction->identity	= wi_retain(wd_store_string_in_column(statement, 2));
				reaction->nick		= wi_retain(wd_store_string_in_column(statement, 3));
				reaction->login		= wi_retain(wd_store_string_in_column(statement, 4));
				reaction->count		= sqlite3_column_int64(statement, 5);
				
				wi_mutable_array_add_data(reactions, reaction);
			}
			
			sqlite3_finalize(statement);
		}
		
		if(result != SQLITE_DONE) {
			wd_store_fail();
			reactions = NULL;
		}
	}
	
	wi_lock_unlock(wd_store_lock);
	
	return reactions;
}



/* The boards with entries to which the account has reacted, and 0 for the public chat, or NULL if it fails */
wi_mutable_array_t * wd_store_boards_with_reactions(wi_string_t *identity) {
	wi_mutable_array_t	*numbers = NULL;
	
	wi_lock_lock(wd_store_lock);
	
	if(wd_store_connect()) {
		numbers = wd_store_read_numbers(
			"SELECT 0 WHERE EXISTS (SELECT 1 FROM reactions r JOIN entries e ON e.number = r.entry WHERE r.identity = ?1) "
			"UNION SELECT p.board FROM reactions r JOIN posts p ON p.number = r.entry WHERE r.identity = ?1 ORDER BY 1", "s", identity);
		
		if(!numbers)
			wd_store_fail();
	}
	
	wi_lock_unlock(wd_store_lock);
	
	return numbers;
}
